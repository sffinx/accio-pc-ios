#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#include <os/lock.h>
#include "AccioTraceVideo.h"
#include <float.h>
#include <math.h>
#include <stdio.h>

// Fonctions et stockage extraits du fichier de production par test-diagnostic.py.
#include "diagnostic-under-test.inc"

static void checkJSON(NSDictionary *snapshot) {
    NSError *error = nil;
    NSData *encoded = [NSJSONSerialization dataWithJSONObject:snapshot options:0 error:&error];
    NSCAssert(encoded && !error, @"Diagnostic impossible à sérialiser : %@", error);
}

int main(void) {
    @autoreleasepool {
        bureauDiagStart = NSProcessInfo.processInfo.systemUptime;
        NSDictionary *manuel = BureauDiagRapportManuel(@{
            @"v": @1, @"note": @"choix", @"host": @"secret", @"prev": @"secret", @"inconnu": @"secret",
            @"tests": @{@"si": @[@{@"a": @"secret", @"game": @"secret", @"ms": @[@5, @"secret"]}]},
            @"live": @{@"fps": @60, @"token": @"secret", @"rtt": @"secret"},
            @"diag": @{@"an": @{@"code": @{@"d": @"secret", @"n": @2}},
                       @"ev": @[@[@10, @"step", @{@"ms": @4, @"adresse": @"secret"}]]},
            @"issues": @[@{@"c": @"err", @"s": @"e", @"d": @"secret"}]
        });
        checkJSON(manuel);
        NSCAssert(![manuel.description containsString:@"secret"] &&
                  [manuel[@"note"] isEqual:@"choix"] && [manuel[@"live"][@"fps"] isEqual:@60] &&
                  [manuel[@"diag"][@"ev"][0][2][@"ms"] isEqual:@4], @"Filtrage du rapport manuel incorrect");
        BureauDiagReset();
        for (unsigned i = 0; i < 2000; i++) BureauDiagStat(@"serie", i < 1000 ? 0 : 10);
        BureauDiagStat(@"serie", NAN);
        BureauDiagStat(@"serie", INFINITY);
        BureauDiagStat(@"serie", -INFINITY);
        BureauDiagStat(@"inconnue", NAN);
        BureauDiagStat(@"extreme", DBL_MAX);
        BureauDiagStat(@"extreme", -DBL_MAX);
        BureauDiagStat(@"precision", 0.144);
        NSDictionary *first = BureauDiagSnapshot();
        NSCAssert(([first[@"st"][@"serie"] isEqual:@[@2000, @0, @10, @5, @10]]),
                  @"Moyenne arrondie réinjectée, ou valeur non finie comptée");
        NSCAssert(!first[@"st"][@"inconnue"], @"NaN enregistré comme une mesure");
        NSCAssert([first[@"st"][@"precision"][3] doubleValue] == 0.1,
                  @"Arrondi de rapport absent");
        NSCAssert([bureauDiagStats[@"precision"][3] doubleValue] == 0.144,
                  @"Le rapport a modifié la précision conservée");
        NSCAssert([first[@"st"][@"extreme"][3] doubleValue] == 0,
                  @"Moyenne de valeurs finies devenue infinie");
        checkJSON(first);

        for (unsigned i = 0; i < 601; i++) BureauDiagEvent(@"essai", @{@"n": @(i)});
        for (unsigned i = 0; i < 365; i++) BureauDiagVideoWindow(@{@"rx": @(i), @"dt": @1.0});
        for (unsigned i = 0; i < 70; i++) BureauDiagVideoFrame((AccioTraceVideo){.numero=i});
        NSDictionary *bounded = BureauDiagSnapshot();
        // Arrêt forcé en session, lancement bref sans vidéo, puis relance manuelle.
        NSDictionary *crash = BureauDiagLirePrecedent(bounded, YES);
        NSMutableDictionary *bref = [@{@"video": @[]} mutableCopy];
        BureauDiagConserverInterruption(bref, crash);
        NSDictionary *repris = BureauDiagLirePrecedent(bref, NO);
        NSCAssert([repris[@"relayed"] boolValue] && [repris[@"crashed"] boolValue] &&
                  [repris[@"snap"] isEqual:bounded], @"Session interrompue écrasée au redémarrage");
        NSMutableDictionary *suivant = [NSMutableDictionary dictionary];
        BureauDiagConserverInterruption(suivant, repris);
        BureauDiagConserverInterruption(suivant, BureauDiagLirePrecedent(bounded, NO));
        BureauDiagConserverInterruption(suivant, BureauDiagLirePrecedent(nil, YES));
        NSCAssert(!suivant[@"interruption"], @"Journal récursif ou arrêt normal signalé");
        suivant[@"video"] = @[@{@"rx": @1}];
        BureauDiagConserverInterruption(suivant, crash);
        NSCAssert(!suivant[@"interruption"], @"La nouvelle session doit rester prioritaire");
        checkJSON(bref);
        NSDictionary *report = @{@"diag": bounded, @"prev": @{@"snap": first}, @"capture": @"test"};
        NSData *json = BureauDiagEncoderRapport(report);
        NSDictionary *sent = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
        NSCAssert([sent isEqual:report], @"Le rapport doit contenir les mesures courantes et précédentes");
        NSString *large = [@"" stringByPaddingToLength:4*1024*1024 withString:@"x" startingAtIndex:0];
        NSDictionary *oversize = @{@"diag": bounded, @"prev": large, @"capture": large};
        json = BureauDiagEncoderRapport(oversize);
        sent = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
        NSCAssert([sent[@"diag"] isEqual:bounded] && [sent[@"omitted"] count] == 2 &&
                  !sent[@"prev"] && !sent[@"capture"] && json.length <= 4*1024*1024,
                  @"Rapport hors limite ou perte des mesures courantes");
        NSCAssert(BureauDiagEncoderRapport(@{@"diag": large}) == nil, @"Corps trop grand accepté");
        NSArray *events = bounded[@"ev"], *windows = bounded[@"video"], *frames = bounded[@"video_frames"];
        NSCAssert(events.count == 600 && [events[0][2][@"n"] unsignedIntValue] == 1,
                  @"La conservation des événements a changé");
        NSCAssert([bounded[@"video_schema"] isEqual:@2] && windows.count == 360 && frames.count == 64,
                  @"Fenêtres ou exemples non bornés");
        NSCAssert([windows.firstObject[@"seq"] unsignedIntValue] == 6 &&
                  [windows.lastObject[@"seq"] unsignedIntValue] == 365,
                  @"Séquence des fenêtres perdue pendant la rotation");
        NSCAssert([frames.firstObject[@"seq"] unsignedIntValue] == 7 &&
                  [frames.lastObject[@"seq"] unsignedIntValue] == 70,
                  @"Séquence des exemples perdue pendant la rotation");
        NSCAssert([windows.lastObject[@"t_ms"] doubleValue] >= 0,
                  @"Horloge de lancement absente");
        NSCAssert([first[@"video"] count] == 0 && [first[@"ev"] count] == 0,
                  @"Un instantané a changé après sa remise à l'appelant");

        NSMutableDictionary *mutable = [@{@"rx": @7, @"t_ms": @(-99), @"seq": @(-99)} mutableCopy];
        BureauDiagVideoWindow(mutable);
        mutable[@"rx"] = @999;
        NSDictionary *copied = [BureauDiagSnapshot()[@"video"] lastObject];
        NSCAssert([copied[@"rx"] isEqual:@7] && [copied[@"seq"] isEqual:@366] &&
                  [copied[@"t_ms"] longLongValue] >= 0,
                  @"Dictionnaire de l'appelant conservé, ou champs réservés écrasés");

        BureauDiagVideoWindow(@{@"pts_ns": @(18446744073709551615ULL), @"absente": NSNull.null,
            @"nan": @(NAN), @"inf": @(INFINITY), @"texte": @"contenu à ne pas conserver",
            @"tableau": @[@1, @2], @"cle incorrecte": @1});
        NSDictionary *invalid = BureauDiagSnapshot();
        NSDictionary *sample = [invalid[@"video"] lastObject];
        NSCAssert([sample[@"pts_ns"] unsignedLongLongValue] == 18446744073709551615ULL,
                  @"Horodatage 64 bits arrondi en double");
        NSCAssert(sample[@"absente"] == NSNull.null && sample[@"nan"] == NSNull.null &&
                  sample[@"inf"] == NSNull.null && sample[@"texte"] == NSNull.null &&
                  sample[@"tableau"] == NSNull.null && !sample[@"cle incorrecte"] &&
                  [sample[@"invalid_fields"] unsignedIntValue] == 5,
                  @"Valeur refusée rendue plausible, ou contenu libre conservé");
        checkJSON(invalid);
        BureauDiagVideoFrame((AccioTraceVideo){.numero=70, .pts=UINT64_MAX, .generation=3,
            .session=501, .decodee=1, .decodage=1.5, .soumission=3, .affichage=17, .cible=7,
            .echeance=8, .ecart=9, .disponible=2, .marge=.25, .cibleManquee=1});
        NSDictionary *trace = [BureauDiagSnapshot()[@"video_frames"] lastObject];
        NSDictionary *attendu = @{@"n":@70, @"pts_ns":@(UINT64_MAX), @"generation":@3,
            @"session_start_ms":@501, @"pull_ms":NSNull.null, @"dec_ms":@1.5, @"submit_ms":@3,
            @"present_ms":@17, @"target_ms":@7, @"deadline_ms":@8, @"gap_ms":@9, @"ready_ms":@2,
            @"margin_ms":@0.25, @"target_miss":@1, @"eligible_gap":@0, @"seq":@71, @"t_ms":trace[@"t_ms"]};
        NSCAssert([trace isEqual:attendu] && [trace[@"t_ms"] longLongValue] >= 0 &&
                  [frames.lastObject[@"n"] unsignedIntValue] == 69, @"Trace incomplète ou rapport précédent modifié");
        BureauDiagVideoFrame((AccioTraceVideo){.recue=1, .retrait=0, .affichage=NAN});
        NSDictionary *invalide = [BureauDiagSnapshot()[@"video_frames"] lastObject];
        NSCAssert([invalide[@"pull_ms"] isEqual:@0] && invalide[@"dec_ms"] == NSNull.null &&
                  invalide[@"present_ms"] == NSNull.null && [invalide[@"invalid_fields"] isEqual:@1],
                  @"Trace invalide ou absente confondue avec zéro");

        NSMutableDictionary *wide = [NSMutableDictionary dictionary];
        for (NSUInteger i = 0; i < BUREAU_DIAG_MAX_VIDEO_FIELDS; i++)
            wide[[NSString stringWithFormat:@"m%lu", (unsigned long)i]] = @(i);
        BureauDiagVideoWindow(wide);
        NSDictionary *full = [BureauDiagSnapshot()[@"video"] lastObject];
        NSCAssert(full.count == BUREAU_DIAG_MAX_VIDEO_FIELDS + 2 && !full[@"invalid_fields"],
                  @"Une fenêtre complète perd des champs");
        wide[@"supplement"] = @1;
        BureauDiagVideoWindow(wide);
        NSDictionary *limited = [BureauDiagSnapshot()[@"video"] lastObject];
        NSCAssert(limited.count == BUREAU_DIAG_MAX_VIDEO_FIELDS + 3 &&
                  [limited[@"invalid_fields"] unsignedIntValue] == 1, @"Nombre de champs non borné");

        BureauDiagReset();
        dispatch_apply(1000, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(size_t i) {
            BureauDiagStat(@"concurrence", 1);
            BureauDiagVideoWindow(@{@"n": @(i)});
            BureauDiagVideoFrame((AccioTraceVideo){.numero=i});
        });
        NSDictionary *parallel = BureauDiagSnapshot();
        NSCAssert([parallel[@"st"][@"concurrence"][0] unsignedIntValue] == 1000 &&
                  [parallel[@"st"][@"concurrence"][3] doubleValue] == 1 &&
                  [parallel[@"video"] count] == 360 &&
                  [parallel[@"video_frames"] count] == 64 &&
                  [[parallel[@"video_frames"] firstObject][@"seq"] unsignedIntValue] == 937 &&
                  [[parallel[@"video_frames"] lastObject][@"seq"] unsignedIntValue] == 1000 &&
                  [[parallel[@"video"] lastObject][@"seq"] unsignedIntValue] == 1000,
                  @"Écritures concurrentes perdues");
        checkJSON(parallel);
        BureauDiagReset();
        BureauDiagVideoWindow(@{@"rx": @0});
        NSDictionary *reset = BureauDiagSnapshot();
        NSCAssert([reset[@"ev"] count] == 0 && [reset[@"st"] count] == 0 &&
                  [reset[@"video_frames"] count] == 0 && [reset[@"video"] count] == 1 &&
                  [[reset[@"video"] firstObject][@"seq"] unsignedIntValue] == 1,
                  @"Réinitialisation incomplète");
        puts("Diagnostic : précision, JSON, conservation, horloge et concurrence vérifiés.");
    }
    return 0;
}
