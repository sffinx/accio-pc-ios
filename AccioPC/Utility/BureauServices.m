#include "../Compatibility/InstallationIdentity.h"
// Services réseau d’Accio PC : diagnostic, connexion TLS au compagnon et canal ACCIO1.

#import "AccioOutils.h"

#pragma mark - Accio PC diagnostics (BureauDiag.h)

#import "BureauDiag.h"
#include <os/lock.h>
#include <fcntl.h>
#include <netdb.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <unistd.h>
#include <errno.h>
#include <math.h>
#include <stdatomic.h>
#include <stdbool.h>

static const NSUInteger BUREAU_DIAG_MAX_EVENTS = 600;
static const NSUInteger BUREAU_DIAG_MAX_VIDEO_WINDOWS = 360;
// La fenêtre complète comprend aussi les mesures natives et les distributions.
// Limite vérifiée contre les producteurs par le test du diagnostic.
static const NSUInteger BUREAU_DIAG_MAX_VIDEO_FIELDS = 192;
static NSTimeInterval bureauDiagStart;
static NSMutableArray *bureauDiagEvents;
static NSMutableDictionary *bureauDiagAnomalies;
static NSMutableDictionary *bureauDiagStats;
static NSMutableArray *bureauDiagVideoWindows;
static AccioTracesVideo bureauDiagVideoFrames;
static os_unfair_lock bureauDiagTraceLock = OS_UNFAIR_LOCK_INIT;
static unsigned long long bureauDiagVideoSequence;
static NSDate *bureauDiagLaunchDate;
static NSDictionary *bureauDiagPrevious;
static BOOL bureauDiagKeyboardShown;
static atomic_uint bureauEtape, bureauRecues, bureauDecodees, bureauAffichees;
static atomic_bool bureauDiagActif;
static atomic_uint bureauDiagCycle;

void BureauDiagEtape(BureauEtape etape) { atomic_store_explicit(&bureauEtape, etape, memory_order_relaxed); }
void BureauDiagReception(void) { atomic_fetch_add_explicit(&bureauRecues, 1, memory_order_relaxed); }
void BureauDiagDecodage(void) { atomic_fetch_add_explicit(&bureauDecodees, 1, memory_order_relaxed); }
void BureauDiagAffichage(void) { atomic_fetch_add_explicit(&bureauAffichees, 1, memory_order_relaxed); }

static NSString *BureauDiagDir(void) {
    NSURL *support = [[NSFileManager defaultManager] URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    NSString *dir = [support.path stringByAppendingPathComponent:@"bureau-diag"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

// Present while the app is in front: still there at the next launch = the app ended abruptly
static void BureauDiagSetRunningFlag(BOOL running) {
    NSString *flag = [BureauDiagDir() stringByAppendingPathComponent:@"en-cours"];
    if (running) {
        [[NSFileManager defaultManager] createFileAtPath:flag contents:nil attributes:nil];
    } else {
        [[NSFileManager defaultManager] removeItemAtPath:flag error:nil];
    }
}

NSDate *BureauDiagLaunchDate(void) {
    return bureauDiagLaunchDate;
}

NSDictionary *BureauDiagPrevious(void) {
    return bureauDiagPrevious;
}

static dispatch_queue_t BureauDiagQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("accio.pc.diag", DISPATCH_QUEUE_SERIAL);
        bureauDiagEvents = [NSMutableArray array];
        bureauDiagAnomalies = [NSMutableDictionary dictionary];
        bureauDiagStats = [NSMutableDictionary dictionary];
        bureauDiagVideoWindows = [NSMutableArray array];
    });
    return queue;
}

static long long BureauDiagNow(void) {
    return (long long)(([NSProcessInfo processInfo].systemUptime - bureauDiagStart) * 1000);
}

BOOL BureauDiagKeyboardShown(void) {
    return bureauDiagKeyboardShown;
}

double BureauDiagUptime(void) {
    return [NSProcessInfo processInfo].systemUptime - bureauDiagStart;
}

void BureauDiagReset(void) {
    dispatch_sync(BureauDiagQueue(), ^{
        [bureauDiagEvents removeAllObjects];
        [bureauDiagAnomalies removeAllObjects];
        [bureauDiagStats removeAllObjects];
        [bureauDiagVideoWindows removeAllObjects];
        os_unfair_lock_lock(&bureauDiagTraceLock);
        bureauDiagVideoFrames = (AccioTracesVideo){0};
        os_unfair_lock_unlock(&bureauDiagTraceLock);
        bureauDiagVideoSequence = 0;
    });
}

void BureauDiagEvent(NSString *code, NSDictionary *data) {
    long long t = BureauDiagNow();
    dispatch_async(BureauDiagQueue(), ^{
        [bureauDiagEvents addObject:(data.count > 0 ? @[@(t), code, data] : @[@(t), code])];
        if (bureauDiagEvents.count > BUREAU_DIAG_MAX_EVENTS) {
            [bureauDiagEvents removeObjectsInRange:NSMakeRange(0, bureauDiagEvents.count - BUREAU_DIAG_MAX_EVENTS)];
        }
    });
}

void BureauDiagAnomaly(NSString *code, NSString *detail) {
    long long t = BureauDiagNow();
    BureauDiagEvent(@"!", @{@"c": code});
    dispatch_async(BureauDiagQueue(), ^{
        NSDictionary *old = bureauDiagAnomalies[code];
        bureauDiagAnomalies[code] = @{@"n": @([old[@"n"] integerValue] + 1), @"d": detail ?: @"", @"t": @(t)};
    });
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:AccioKeyDiagAnomaly object:nil userInfo:@{@"c": code}];
    });
}

// Ne jamais réinjecter un arrondi dans la moyenne suivante. Avec mille zéros puis mille
// dizaines, un arrondi à chaque ajout pouvait laisser la moyenne à zéro au lieu de cinq.
// Les signes opposés évitent la soustraction qui pourrait déborder pour deux valeurs finies.
static double BureauDiagAverage(double previous, double value, double count) {
    if (count <= 0) return value;
    double total = count + 1;
    if (signbit(previous) == signbit(value)) return previous + (value - previous) / total;
    return previous * (count / total) + value / total;
}

static double BureauDiagRound(double value) {
    double scaled = value * 10;
    return isfinite(scaled) ? round(scaled) / 10 : value;
}

void BureauDiagStat(NSString *code, double value) {
    if (!isfinite(value) || !code.length) {
        return;
    }
    dispatch_async(BureauDiagQueue(), ^{
        NSArray *old = bureauDiagStats[code];
        double n = old ? [old[0] doubleValue] : 0;
        double mn = old ? MIN([old[1] doubleValue], value) : value;
        double mx = old ? MAX([old[2] doubleValue], value) : value;
        double avg = BureauDiagAverage(old ? [old[3] doubleValue] : 0, value, n);
        bureauDiagStats[code] = @[@(n + 1), @(mn), @(mx), @(avg), @(value)];
    });
}

// Une copie de scalaires seulement : les buffers, les contenus du PC et les textes libres
// ne peuvent pas entrer dans cette télémétrie. Une mesure indisponible reste explicite.
static NSDictionary *BureauDiagVideoEntry(NSDictionary *mesures, long long timestamp) {
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    NSUInteger invalid = 0;
    static NSCharacterSet *interdits;
    static dispatch_once_t uneFois;
    dispatch_once(&uneFois, ^{
        interdits = [NSCharacterSet characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"].invertedSet;
    });
    for (id key in mesures) {
        if (![key isKindOfClass:NSString.class] || ![key length] || [key length] > 64 ||
            [key rangeOfCharacterFromSet:interdits].location != NSNotFound) {
            invalid++;
            continue;
        }
        if ([key isEqual:@"t_ms"] || [key isEqual:@"seq"] || [key isEqual:@"invalid_fields"]) continue;
        if (entry.count >= BUREAU_DIAG_MAX_VIDEO_FIELDS) { invalid++; continue; }
        id value = mesures[key];
        if ([value isKindOfClass:NSNumber.class] && isfinite([value doubleValue])) {
            entry[key] = value;
        } else {
            entry[key] = NSNull.null;
            if (value != NSNull.null) invalid++;
        }
    }
    entry[@"t_ms"] = @(timestamp);
    if (invalid) entry[@"invalid_fields"] = @(invalid);
    return [entry copy];
}

void BureauDiagVideoWindow(NSDictionary *mesures) {
    NSDictionary *entry = BureauDiagVideoEntry(mesures, BureauDiagNow());
    dispatch_async(BureauDiagQueue(), ^{
        NSMutableDictionary *numbered = [entry mutableCopy];
        numbered[@"seq"] = @(++bureauDiagVideoSequence);
        [bureauDiagVideoWindows addObject:[numbered copy]];
        if (bureauDiagVideoWindows.count > BUREAU_DIAG_MAX_VIDEO_WINDOWS) {
            [bureauDiagVideoWindows removeObjectAtIndex:0];
        }
    });
}

void BureauDiagVideoFrame(AccioTraceVideo image) {
    long long instant = BureauDiagNow();
    os_unfair_lock_lock(&bureauDiagTraceLock);
    AccioNoterTrace(&bureauDiagVideoFrames, image, instant);
    os_unfair_lock_unlock(&bureauDiagTraceLock);
}

// Construire les dictionnaires seulement pour les exemples conservés. Le verrou
// ne couvre que la copie des scalaires, jamais les allocations ni la validation.
static NSArray *BureauDiagVideoSamples(const AccioTracesVideo *journal) {
    NSMutableArray *resultat = [NSMutableArray arrayWithCapacity:AccioCapaciteTraces];
    for (uint64_t i = AccioDebutTraces(journal); i < journal->total; ++i) {
        const AccioEchantillonVideo *trace = &journal->traces[i % AccioCapaciteTraces];
        AccioTraceVideo f = trace->image;
        NSMutableDictionary *entry = [BureauDiagVideoEntry(@{
            @"n":@(f.numero), @"pts_ns":@(f.pts), @"generation":@(f.generation),
            @"session_start_ms":@(f.session),
            @"pull_ms":f.recue ? @(f.retrait) : (id)NSNull.null,
            @"dec_ms":f.decodee ? @(f.decodage) : (id)NSNull.null,
            @"submit_ms":@(f.soumission), @"present_ms":@(f.affichage),
            @"target_ms":@(f.cible), @"deadline_ms":@(f.echeance), @"gap_ms":@(f.ecart),
            @"ready_ms":@(f.disponible), @"margin_ms":@(f.marge),
            @"target_miss":@(f.cibleManquee), @"eligible_gap":@(f.creneauManque)
        }, trace->instant) mutableCopy];
        entry[@"seq"] = @(i + 1);
        [resultat addObject:[entry copy]];
    }
    return [resultat copy];
}

// Une relance en arrière-plan pour clore la connexion peut être suivie d'un second
// lancement. Transmettre une seule fois la session interrompue, sans chaîne de journaux.
static void BureauDiagConserverInterruption(NSMutableDictionary *snap, NSDictionary *precedent) {
    NSDictionary *ancien = precedent[@"snap"];
    if ([precedent[@"crashed"] boolValue] && ![precedent[@"relayed"] boolValue] &&
        [ancien isKindOfClass:NSDictionary.class] && !ancien[@"interruption"] &&
        ![snap[@"video"] count] && !snap[@"an"][@"main_unresponsive"] &&
        ([ancien[@"video"] count] || ancien[@"an"][@"main_unresponsive"])) {
        snap[@"interruption"] = ancien;
    }
}

static NSDictionary *BureauDiagLirePrecedent(NSDictionary *snap, BOOL brutal) {
    if (![snap isKindOfClass:NSDictionary.class]) return brutal ? @{@"crashed": @YES, @"snap": NSNull.null} : nil;
    if ([snap[@"interruption"] isKindOfClass:NSDictionary.class]) {
        return @{@"crashed": @YES, @"snap": snap[@"interruption"], @"relayed": @YES};
    }
    return @{@"crashed": @(brutal), @"snap": snap};
}

void BureauDiagPersist(void) {
    NSISO8601DateFormatter *iso = [[NSISO8601DateFormatter alloc] init];
    iso.formatOptions |= NSISO8601DateFormatWithFractionalSeconds;
    NSMutableDictionary *snap = [BureauDiagSnapshot() mutableCopy];
    snap[@"t0"] = [iso stringFromDate:bureauDiagLaunchDate ?: [NSDate date]];
    snap[@"saved"] = [iso stringFromDate:[NSDate date]];
    BureauDiagConserverInterruption(snap, bureauDiagPrevious);
    NSData *data = [NSJSONSerialization dataWithJSONObject:snap options:0 error:nil];
    [data writeToFile:[BureauDiagDir() stringByAppendingPathComponent:@"precedent.json"] atomically:YES];
}

NSDictionary *BureauDiagSnapshot(void) {
    __block NSMutableDictionary *snapshot;
    __block AccioTracesVideo traces;
    dispatch_sync(BureauDiagQueue(), ^{
        os_unfair_lock_lock(&bureauDiagTraceLock);
        traces = bureauDiagVideoFrames;
        os_unfair_lock_unlock(&bureauDiagTraceLock);
        NSMutableDictionary *stats = [NSMutableDictionary dictionaryWithCapacity:bureauDiagStats.count];
        [bureauDiagStats enumerateKeysAndObjectsUsingBlock:^(NSString *code, NSArray *raw, BOOL *stop) {
            (void)stop;
            stats[code] = @[raw[0], @(BureauDiagRound([raw[1] doubleValue])),
                @(BureauDiagRound([raw[2] doubleValue])), @(BureauDiagRound([raw[3] doubleValue])),
                @(BureauDiagRound([raw[4] doubleValue]))];
        }];
        snapshot = [@{@"ev": [bureauDiagEvents copy], @"an": [bureauDiagAnomalies copy], @"st": [stats copy],
            @"video_schema": @2, @"video": [bureauDiagVideoWindows copy]} mutableCopy];
    });
    snapshot[@"video_frames"] = BureauDiagVideoSamples(&traces);
    return [snapshot copy];
}

// Les codes d’événement proviennent des points de mesure du client. Ne jamais copier les
// textes d’erreur du système, les adresses des sondes ou les paramètres d’une requête.
static NSDictionary *BureauDiagValeurs(NSDictionary *mesures, NSArray<NSString *> *cles) {
    NSMutableDictionary *resultat = [NSMutableDictionary dictionary];
    if (![mesures isKindOfClass:NSDictionary.class]) return resultat;
    for (NSString *cle in cles) {
        id v = mesures[cle];
        if ([v isKindOfClass:NSNumber.class] && isfinite([v doubleValue])) resultat[cle] = v;
    }
    return resultat;
}

NSDictionary *BureauDiagRapportManuel(NSDictionary *rapport) {
    NSMutableDictionary *r = [NSMutableDictionary dictionary];
    // Les seules données libres sont la note et la capture choisies dans l’aperçu.
    for (NSString *cle in @[@"v", @"rapport", @"t", @"t0", @"note", @"capture"]) {
        if (rapport[cle]) r[cle] = rapport[cle];
    }
    r[@"why"] = @"manuel";
    NSDictionary *app = rapport[@"app"];
    r[@"app"] = @{@"v": app[@"v"] ?: @"", @"b": app[@"b"] ?: @"", @"c": app[@"c"] ?: @""};
    NSDictionary *dev = rapport[@"dev"];
    NSMutableDictionary *materiel = [BureauDiagValeurs(dev, @[@"sc", @"hz", @"lowpow", @"heat", @"batt", @"mem_mb"]) mutableCopy];
    for (NSString *cle in @[@"ios", @"m", @"px", @"safe", @"win"]) {
        if (dev[cle]) materiel[cle] = dev[cle];
    }
    r[@"dev"] = materiel;
    r[@"net"] = BureauDiagValeurs(rapport[@"net"], @[@"wifi", @"cell", @"mob", @"exp", @"con"]);
    r[@"set"] = BureauDiagValeurs(rapport[@"set"], @[@"w", @"h", @"fps", @"kbps", @"codec", @"legacy_pacing"]);
    r[@"live"] = BureauDiagValeurs(rapport[@"live"], @[@"fps", @"req_fps", @"drop_pct", @"rtt", @"rtt_var", @"host_ms", @"kbps", @"video_w", @"video_h", @"zoom", @"audio_ms"]);

    NSDictionary *tests = rapport[@"tests"];
    NSMutableArray *latences = [NSMutableArray array];
    for (NSDictionary *sonde in tests[@"si"]) {
        NSMutableDictionary *etape = [BureauDiagValeurs(sonde, @[@"ok", @"st"]) mutableCopy];
        NSMutableArray *temps = [NSMutableArray array];
        for (id ms in sonde[@"ms"]) {
            if ([ms isKindOfClass:NSNumber.class] && isfinite([ms doubleValue])) [temps addObject:ms];
        }
        etape[@"ms"] = temps;
        [latences addObject:etape];
    }
    NSMutableDictionary *chemins = [NSMutableDictionary dictionary];
    for (NSString *type in @[@"partout", @"local"]) {
        NSDictionary *voie = tests[@"paths"][type];
        NSMutableDictionary *etat = [BureauDiagValeurs(voie, @[@"si", @"helper", @"hms"]) mutableCopy];
        if (voie[@"r"] && [@[@"ok", @"fail", @"login", @"untested", @"other_net"] containsObject:voie[@"r"]]) etat[@"r"] = voie[@"r"];
        chemins[type] = etat;
    }
    r[@"tests"] = @{@"si": latences, @"paths": chemins, @"helper": BureauDiagValeurs(tests[@"helper"], @[@"ok", @"ms"])};
    NSDictionary *journal = rapport[@"diag"];
    NSMutableDictionary *propre = [NSMutableDictionary dictionary];
    // Les fenêtres, échantillons et statistiques ne contiennent que des mesures numériques.
    for (NSString *cle in @[@"video_schema", @"video", @"video_frames", @"st"]) {
        if (journal[cle]) propre[cle] = journal[cle];
    }
    NSMutableDictionary *anomalies = [NSMutableDictionary dictionary];
    for (NSString *cle in journal[@"an"]) {
        anomalies[cle] = BureauDiagValeurs(journal[@"an"][cle], @[@"n", @"t"]);
    }
    propre[@"an"] = anomalies;
    NSMutableArray *evenements = [NSMutableArray array];
    for (NSArray *ev in journal[@"ev"]) {
        if (ev.count < 2) continue;
        NSDictionary *mesures = BureauDiagValeurs(ev.count > 2 ? ev[2] : nil,
            @[@"ms", @"ok", @"fps", @"kbps", @"w", @"h", @"code", @"status", @"err", @"drop", @"delay", @"rtt"]);
        [evenements addObject:mesures.count ? @[ev[0], ev[1], mesures] : @[ev[0], ev[1]]];
    }
    propre[@"ev"] = evenements;
    r[@"diag"] = propre;
    NSMutableArray *incidents = [NSMutableArray array];
    for (NSDictionary *i in rapport[@"issues"]) {
        if (i[@"c"] && i[@"s"]) [incidents addObject:@{@"c": i[@"c"], @"s": i[@"s"]}];
    }
    r[@"issues"] = incidents;
    return r;
}

NSData *BureauDiagEncoderRapport(NSDictionary *rapport) {
    // MBDIAG1 limite le corps JSON à 4 Mio. Ne sacrifier ni les mesures courantes
    // ni le journal d’origine pour faire de la place à un rapport antérieur.
    const NSUInteger limite = 4 * 1024 * 1024;
    NSMutableDictionary *copie = [rapport mutableCopy];
    NSMutableArray *omis = [NSMutableArray array];
    for (NSString *cle in @[@"prev", @"capture", @""]) {
        NSData *json = [NSJSONSerialization dataWithJSONObject:copie options:0 error:nil];
        if (!json || json.length <= limite) return json;
        if (copie[cle]) {
            [copie removeObjectForKey:cle];
            [omis addObject:cle];
            copie[@"omitted"] = omis;
        }
    }
    return nil;
}

void BureauDiagInstall(void) {
    bureauDiagStart = [NSProcessInfo processInfo].systemUptime;
    bureauDiagLaunchDate = [NSDate date];
    BureauDiagQueue();
    // Before 0.16.0 the journal was a switch (off by default): it now always runs, bounded
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:AccioKeyDiagnostic];
    // Previous run: its journal, and whether it ended abruptly while in front
    NSString *dir = BureauDiagDir();
    BOOL crashed = [[NSFileManager defaultManager] fileExistsAtPath:[dir stringByAppendingPathComponent:@"en-cours"]];
    NSData *previous = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"precedent.json"]];
    NSDictionary *snap = previous != nil ? [NSJSONSerialization JSONObjectWithData:previous options:0 error:nil] : nil;
    bureauDiagPrevious = BureauDiagLirePrecedent(snap, crashed);
    BureauDiagSetRunningFlag(YES);
    BureauDiagEvent(@"launch", nil);
    if (crashed) {
        BureauDiagAnomaly(@"crash_prev", @"Fermeture brutale lors de la dernière utilisation.");
    }
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    NSDictionary *names = @{
        UIApplicationDidBecomeActiveNotification: @"active",
        UIApplicationWillResignActiveNotification: @"inactive",
        UIApplicationDidEnterBackgroundNotification: @"bg",
        UIApplicationWillEnterForegroundNotification: @"fg",
    };
    for (NSString *name in names) {
        NSString *code = names[name];
        [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            if ([name isEqual:UIApplicationDidBecomeActiveNotification]) {
                atomic_store(&bureauDiagActif, true);
            } else if ([name isEqual:UIApplicationWillResignActiveNotification]) {
                atomic_store(&bureauDiagActif, false);
                atomic_fetch_add(&bureauDiagCycle, 1);
            }
            BureauDiagEvent(code, nil);
        }];
    }
    [center addObserverForName:UIKeyboardDidShowNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        if (!bureauDiagKeyboardShown) {
            bureauDiagKeyboardShown = YES;
            BureauDiagEvent(@"kb_show", nil);
        }
    }];
    [center addObserverForName:UIKeyboardDidHideNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        if (bureauDiagKeyboardShown) {
            bureauDiagKeyboardShown = NO;
            BureauDiagEvent(@"kb_hide", nil);
        }
    }];
    // Running flag and journal on disk follow the app in and out of the screen
    [center addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        BureauDiagSetRunningFlag(NO);
        BureauDiagPersist();
    }];
    [center addObserverForName:UIApplicationWillTerminateNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        BureauDiagSetRunningFlag(NO);
        BureauDiagPersist();
    }];
    [center addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        BureauDiagSetRunningFlag(YES);
    }];
    [center addObserverForName:UIApplicationDidReceiveMemoryWarningNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        BureauDiagAnomaly(@"memory", @"iOS a signalé un manque de mémoire.");
    }];
    [center addObserverForName:NSProcessInfoThermalStateDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        NSProcessInfoThermalState state = [NSProcessInfo processInfo].thermalState;
        BureauDiagEvent(@"heat", @{@"s": @(state)});
        if (state >= NSProcessInfoThermalStateSerious) {
            BureauDiagAnomaly(@"heat", @"Téléphone très chaud : iOS peut réduire les performances (images perdues, saccades).");
        }
    }];
    [center addObserverForName:NSProcessInfoPowerStateDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        BureauDiagEvent(@"lowpower", @{@"on": @([NSProcessInfo processInfo].lowPowerModeEnabled)});
    }];
    [center addObserverForName:UIDeviceOrientationDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        BureauDiagEvent(@"orient", @{@"o": @([UIDevice currentDevice].orientation)});
    }];

    // Une seule sonde en vol. Sauver la preuve depuis la file de fond, sans attendre
    // le déblocage de l'interface ni prendre le verrou vidéo. Le seuil reste 500 ms.
    static dispatch_source_t watch;
    watch = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_timer(watch, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC / 2, NSEC_PER_SEC / 20);
    static int ticks = 0;
    static atomic_bool enAttente;
    static BOOL signale;
    static unsigned cycle, recues, decodees, affichees;
    static NSTimeInterval envoi;
    dispatch_source_set_event_handler(watch, ^{
        if (++ticks % 60 == 0) BureauDiagPersist();
        if (!atomic_load(&bureauDiagActif)) return;
        NSTimeInterval sent = NSProcessInfo.processInfo.systemUptime;
        unsigned courant = atomic_load(&bureauDiagCycle);
        if (atomic_load(&enAttente)) {
            if (!signale && courant == cycle && sent - envoi >= .5) {
                signale = YES;
                BureauDiagEvent(@"main_stall", @{@"ms": @((sent - envoi) * 1000),
                    @"stage": @(atomic_load(&bureauEtape)), @"rx": @(atomic_load(&bureauRecues) - recues),
                    @"dec": @(atomic_load(&bureauDecodees) - decodees),
                    @"disp": @(atomic_load(&bureauAffichees) - affichees)});
                BureauDiagAnomaly(@"main_unresponsive", @"L’interface ne répond plus depuis au moins 500 ms.");
                BureauDiagPersist();
            }
            return;
        }
        cycle = courant;
        signale = NO;
        envoi = sent;
        recues = atomic_load(&bureauRecues);
        decodees = atomic_load(&bureauDecodees);
        affichees = atomic_load(&bureauAffichees);
        atomic_store(&enAttente, true);
        dispatch_async(dispatch_get_main_queue(), ^{
            atomic_store(&enAttente, false);
            if (courant != atomic_load(&bureauDiagCycle) || !atomic_load(&bureauDiagActif)) return;
            double lag = ([NSProcessInfo processInfo].systemUptime - sent) * 1000;
            if (lag > 100) {
                BureauDiagStat(@"main_lag_ms", lag);
            }
            if (lag > 500) {
                BureauDiagEvent(@"main_resumed", @{@"ms": @(lag)});
            }
        });
    });
    dispatch_resume(watch);
}

#import "AccioIdentite.h"
#include <openssl/ssl.h>
#include <openssl/pem.h>
#include <openssl/err.h>

static int BureauConnect(NSString *address, unsigned short port, double timeoutSeconds) {
    struct addrinfo hints = {0};
    struct addrinfo *res = NULL;
    hints.ai_socktype = SOCK_STREAM;
    char portString[8];
    snprintf(portString, sizeof(portString), "%u", port);
    if (address.length == 0 || getaddrinfo(address.UTF8String, portString, &hints, &res) != 0 || res == NULL) {
        return -1;
    }
    int fd = socket(res->ai_family, res->ai_socktype, res->ai_protocol);
    if (fd < 0) {
        freeaddrinfo(res);
        return -1;
    }
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    int flags = fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    int rc = connect(fd, res->ai_addr, res->ai_addrlen);
    freeaddrinfo(res);
    if (rc != 0 && errno != EINPROGRESS) {
        close(fd);
        return -1;
    }
    if (rc != 0) {
        fd_set writable;
        FD_ZERO(&writable);
        FD_SET(fd, &writable);
        struct timeval wait = { 3, 0 };
        int err = 0;
        socklen_t len = sizeof(err);
        if (select(fd + 1, NULL, &writable, NULL, &wait) <= 0 ||
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) != 0 || err != 0) {
            close(fd);
            return -1;
        }
    }
    fcntl(fd, F_SETFL, flags);
    struct timeval timeout = { (long)timeoutSeconds, 0 };
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    return fd;
}

static int BureauVerifyPeer(X509_STORE_CTX *store, void *context) {
    NSData *expected = (__bridge NSData *)context;
    X509 *peer = X509_STORE_CTX_get0_cert(store);
    unsigned char *der = NULL;
    int length = peer ? i2d_X509(peer, &der) : 0;
    int ok = length > 0 && (NSUInteger)length == expected.length && memcmp(der, expected.bytes, length) == 0;
    OPENSSL_free(der);
    return ok;
}

// Select an identity without granting trust. Both handshakes still verify the pin.
static int BureauSelectIdentity(SSL *tls, NSData *fingerprint) {
    if (fingerprint.length != 32) return 0;
    const unsigned char *bytes = fingerprint.bytes;
    char name[72] = "accio.";
    for (NSUInteger i = 0; i < 32; i++) {
        if (i == 16) name[38] = '.';
        snprintf(name + 6 + 2 * i + (i >= 16), 3, "%02x", bytes[i]);
    }
    return SSL_set_tlsext_host_name(tls, name);
}

// Post-quantum hybrid key exchange only (RFC 10024), TLS 1.3 only, as on the PC
// (accio_pc_securite::tls): X25519MLKEM768 first, SecP256r1MLKEM768 for FIPS-curve stacks.
// No classical group is offered, so no peer can fall back to one.
static int BureauTLSHybrid(SSL_CTX *ctx) {
    return SSL_CTX_set_min_proto_version(ctx, TLS1_3_VERSION) == 1 &&
        SSL_CTX_set1_groups_list(ctx, "X25519MLKEM768:SecP256r1MLKEM768") == 1;
}

// Defense in depth after the handshake: TLS 1.3 and one of the two hybrid groups.
static BOOL BureauTLSHybridNegotiated(SSL *tls) {
    if (SSL_version(tls) != TLS1_3_VERSION) return NO;
    const char *name = SSL_group_to_name(tls, SSL_get_negotiated_group(tls));
    return name && (strcmp(name, "X25519MLKEM768") == 0 || strcmp(name, "SecP256r1MLKEM768") == 0);
}

// SSL_connect, then the hybrid check. A peer without a hybrid exchange is never used, and the
// refusal is recorded in the diagnostic (never silent).
static BOOL BureauTLSConnect(SSL *tls) {
    ERR_clear_error();
    if (SSL_connect(tls) == 1) {
        if (BureauTLSHybridNegotiated(tls)) return YES;
        BureauDiagEvent(@"tls_classique", nil);
        return NO;
    }
    int reason = ERR_GET_REASON(ERR_peek_last_error());
    if (reason == SSL_R_SSLV3_ALERT_HANDSHAKE_FAILURE || reason == SSL_R_NO_SHARED_GROUPS ||
        reason == SSL_R_BAD_KEY_SHARE || reason == SSL_R_WRONG_CURVE || reason == SSL_R_UNSUPPORTED_PROTOCOL ||
        reason == SSL_R_TLSV1_ALERT_PROTOCOL_VERSION) {
        BureauDiagEvent(@"tls_hybride_refuse", @{@"r": @(reason)});
    }
    return NO;
}

static NSData *BureauCertificateHash(NSData *certificate) {
    unsigned char hash[32];
    unsigned int length = 0;
    if (!certificate.length || EVP_Digest(certificate.bytes, certificate.length, hash, &length, EVP_sha256(), NULL) != 1 || length != 32) return nil;
    return [NSData dataWithBytes:hash length:32];
}

// Hybrid proof right after the TLS handshake (ACCIOPQ1, docs/collage.md of the companion): this
// app signs the connection's TLS exporter with its ML-DSA-87 key (FIPS 204); the PC answers with
// what its engine holds of that key and its own ML-DSA-87 proof. The PC's key is kept on first
// sight, on a channel already pinned by its classical certificate with a hybrid ML-KEM exchange,
// and required from then on: a missing, foreign or invalid proof closes the connection.
static const char BureauPQLabel[] = "EXPORTER-Accio-preuve-hybride-v1";
static const char BureauPQContext[] = "Accio PC - preuve hybride v1"; // signed with its final NUL
enum { BureauPQSignature = 4627, BureauPQCertificateMax = 16 * 1024 };

static NSMutableDictionary<NSString *, NSNumber *> *BureauPQHeldTable(void) {
    static NSMutableDictionary<NSString *, NSNumber *> *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ table = [NSMutableDictionary dictionary]; });
    return table;
}

static NSString *BureauPQKey(NSData *serverCert) {
    NSData *hash = BureauCertificateHash(serverCert);
    if (hash.length != 32) return nil;
    NSMutableString *key = [NSMutableString stringWithString:@"AccioPQ."];
    for (NSUInteger i = 0; i < 32; i++) [key appendFormat:@"%02x", ((const uint8_t *)hash.bytes)[i]];
    return key;
}

NSData *BureauHostPQPin(NSData *serverCert) {
    NSString *key = BureauPQKey(serverCert);
    NSData *pin = key ? [NSUserDefaults.standardUserDefaults dataForKey:key] : nil;
    return pin.length == 32 ? pin : nil;
}

int BureauHostPQHeld(NSData *serverCert) {
    NSString *key = BureauPQKey(serverCert);
    NSMutableDictionary<NSString *, NSNumber *> *table = BureauPQHeldTable();
    @synchronized (table) { return key ? table[key].intValue : 0; }
}

void BureauHostPQNoteHeld(NSData *serverCert, int held) {
    NSString *key = BureauPQKey(serverCert);
    NSMutableDictionary<NSString *, NSNumber *> *table = BureauPQHeldTable();
    if (!key || held < 0 || held > 2) return;
    @synchronized (table) { table[key] = @(held); }
}

void BureauHostPQForget(NSData *serverCert) {
    NSString *key = BureauPQKey(serverCert);
    if (!key) return;
    [NSUserDefaults.standardUserDefaults removeObjectForKey:key];
    NSMutableDictionary<NSString *, NSNumber *> *table = BureauPQHeldTable();
    @synchronized (table) { [table removeObjectForKey:key]; }
}

static NSData *BureauPQMessage(uint8_t role, const uint8_t exporter[32]) {
    NSMutableData *message = [NSMutableData dataWithBytes:BureauPQContext length:sizeof(BureauPQContext)];
    [message appendBytes:&role length:1];
    [message appendBytes:exporter length:32];
    return message;
}

// ML-DSA-87 signature of `role` over this connection, checked with the key of `certificate` (DER).
static BOOL BureauPQVerify(NSData *certificate, const uint8_t *signature, size_t length,
                           uint8_t role, const uint8_t exporter[32]) {
    const unsigned char *cursor = certificate.bytes;
    X509 *x509 = d2i_X509(NULL, &cursor, (long)certificate.length);
    EVP_PKEY *key = x509 ? X509_get0_pubkey(x509) : NULL;
    EVP_MD_CTX *ctx = EVP_MD_CTX_new();
    NSData *message = BureauPQMessage(role, exporter);
    BOOL valid = key && ctx && cursor == (const unsigned char *)certificate.bytes + certificate.length &&
        EVP_PKEY_is_a(key, "ML-DSA-87") && length == BureauPQSignature &&
        EVP_DigestVerifyInit_ex(ctx, NULL, NULL, NULL, NULL, key, NULL) == 1 &&
        EVP_DigestVerify(ctx, signature, length, message.bytes, message.length) == 1;
    EVP_MD_CTX_free(ctx);
    X509_free(x509);
    return valid;
}

// This app's proof: certificate length (2 bytes, big-endian), certificate DER, signature.
static NSData *BureauPQProve(const uint8_t exporter[32]) {
    NSData *certPem = [AccioIdentite certificatPQ], *keyPem = [AccioIdentite clePQ];
    if (!certPem.length || !keyPem.length) return nil;
    BIO *certBio = BIO_new_mem_buf(certPem.bytes, (int)certPem.length);
    BIO *keyBio = BIO_new_mem_buf(keyPem.bytes, (int)keyPem.length);
    X509 *x509 = certBio ? PEM_read_bio_X509(certBio, NULL, NULL, NULL) : NULL;
    EVP_PKEY *key = keyBio ? PEM_read_bio_PrivateKey(keyBio, NULL, NULL, NULL) : NULL;
    EVP_MD_CTX *ctx = EVP_MD_CTX_new();
    unsigned char *der = NULL;
    int derLength = x509 ? i2d_X509(x509, &der) : 0;
    NSMutableData *proof = nil;
    size_t signatureLength = BureauPQSignature;
    uint8_t signature[BureauPQSignature];
    NSData *message = BureauPQMessage('A', exporter);
    if (key && ctx && derLength > 0 && (NSUInteger)derLength <= BureauPQCertificateMax &&
        EVP_PKEY_is_a(key, "ML-DSA-87") && X509_check_private_key(x509, key) == 1 &&
        EVP_DigestSignInit_ex(ctx, NULL, NULL, NULL, NULL, key, NULL) == 1 &&
        EVP_DigestSign(ctx, signature, &signatureLength, message.bytes, message.length) == 1 &&
        signatureLength == BureauPQSignature) {
        uint8_t size[2] = {(uint8_t)(derLength >> 8), (uint8_t)derLength};
        proof = [NSMutableData dataWithBytes:size length:2];
        [proof appendBytes:der length:(NSUInteger)derLength];
        [proof appendBytes:signature length:signatureLength];
    }
    OPENSSL_free(der);
    EVP_MD_CTX_free(ctx);
    EVP_PKEY_free(key);
    X509_free(x509);
    BIO_free(certBio);
    BIO_free(keyBio);
    return proof;
}

static BOOL BureauSSLReadAll(SSL *tls, uint8_t *buffer, size_t length) {
    size_t got = 0;
    while (got < length) {
        int n = SSL_read(tls, buffer + got, (int)MIN(length - got, (size_t)INT_MAX));
        if (n <= 0) return NO;
        got += (size_t)n;
    }
    return YES;
}

static BOOL BureauPQExchange(SSL *tls, NSData *serverCert) {
    uint8_t exporter[32];
    if (SSL_export_keying_material(tls, exporter, sizeof(exporter), BureauPQLabel, strlen(BureauPQLabel),
                                   NULL, 0, 0) != 1) return NO;
    NSData *proof = BureauPQProve(exporter);
    if (!proof) {
        BureauDiagEvent(@"pq_identite", nil);
        return NO;
    }
    NSMutableData *out = [[[NSString stringWithFormat:@"ACCIOPQ1 %lu\n", (unsigned long)proof.length]
        dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [out appendData:proof];
    if (SSL_write(tls, out.bytes, (int)out.length) != (int)out.length) return NO;
    // Reply: "ACCIOPQ1 <bytes>\n", what the PC holds of this app's key (0, 1, 2), its proof.
    static const char prefix[] = "ACCIOPQ1 ";
    const size_t start = sizeof(prefix) - 1;
    char line[24];
    size_t used = 0;
    BOOL complete = NO;
    while (used < sizeof(line) && SSL_read(tls, line + used, 1) == 1) {
        if (line[used] == '\n') { complete = YES; break; }
        used++;
    }
    if (!complete || used <= start || used > start + 5 || memcmp(line, prefix, start) != 0) return NO;
    unsigned long length = 0;
    for (size_t i = start; i < used; i++) {
        if (line[i] < '0' || line[i] > '9') return NO;
        length = length * 10 + (unsigned long)(line[i] - '0');
    }
    if (length < 1 || length > 1 + 2 + BureauPQCertificateMax + BureauPQSignature) return NO;
    NSMutableData *body = [NSMutableData dataWithLength:length];
    uint8_t *bytes = body.mutableBytes;
    if (!BureauSSLReadAll(tls, bytes, length) || bytes[0] > 2) return NO;
    NSData *pinned = BureauHostPQPin(serverCert);
    if (length == 1) {
        // The PC has no ML-DSA-87 identity: refused once its key is known, never downgraded.
        if (pinned) {
            BureauDiagEvent(@"pq_preuve_absente", nil);
            return NO;
        }
        BureauHostPQNoteHeld(serverCert, bytes[0]);
        return YES;
    }
    size_t certificateLength = length >= 3 ? ((size_t)bytes[1] << 8 | bytes[2]) : 0;
    if (!certificateLength || certificateLength > BureauPQCertificateMax ||
        length != 3 + certificateLength + BureauPQSignature) return NO;
    NSData *certificate = [NSData dataWithBytes:bytes + 3 length:certificateLength];
    NSData *hash = BureauCertificateHash(certificate);
    if (pinned && (hash.length != 32 || CRYPTO_memcmp(hash.bytes, pinned.bytes, 32) != 0)) {
        BureauDiagEvent(@"pq_autre_identite", nil);
        return NO;
    }
    if (!BureauPQVerify(certificate, bytes + 3 + certificateLength, BureauPQSignature, 'P', exporter)) {
        BureauDiagEvent(@"pq_preuve_invalide", nil);
        return NO;
    }
    if (!pinned) {
        NSString *key = BureauPQKey(serverCert);
        if (!key || hash.length != 32) return NO;
        [NSUserDefaults.standardUserDefaults setObject:hash forKey:key];
        BureauDiagEvent(@"pq_pc_retenu", nil);
    }
    BureauHostPQNoteHeld(serverCert, bytes[0]);
    return YES;
}

// Hybrid TLS handshake, then the hybrid proof of both ends.
static BOOL BureauSecureConnect(SSL *tls, NSData *serverCert) {
    return BureauTLSConnect(tls) && BureauPQExchange(tls, serverCert);
}

static int BureauVerifyFingerprint(X509_STORE_CTX *store, void *context) {
    NSData *expected = (__bridge NSData *)context;
    unsigned char hash[32];
    unsigned int length = 0;
    X509 *peer = X509_STORE_CTX_get0_cert(store);
    return peer && expected.length == 32 && X509_digest(peer, EVP_sha256(), hash, &length) == 1 &&
        length == 32 && CRYPTO_memcmp(hash, expected.bytes, 32) == 0;
}

// Called only after QUIC approval. The complete certificate is accepted by the QR/manual pin.
NSData *BureauNativeCertificate(NSString *address, unsigned short port, NSData *fingerprint) {
    if (fingerprint.length != 32) return nil;
    NSData *cert = [AccioIdentite certificat], *keyData = [AccioIdentite cle];
    if (!cert.length || !keyData.length) return nil;
    int fd = BureauConnect(address, port, 3);
    if (fd < 0) return nil;
    BIO *certBio = BIO_new_mem_buf(cert.bytes, (int)cert.length);
    BIO *keyBio = BIO_new_mem_buf(keyData.bytes, (int)keyData.length);
    X509 *client = certBio ? PEM_read_bio_X509(certBio, NULL, NULL, NULL) : NULL;
    EVP_PKEY *key = keyBio ? PEM_read_bio_PrivateKey(keyBio, NULL, NULL, NULL) : NULL;
    SSL_CTX *ctx = SSL_CTX_new(TLS_client_method());
    SSL *tls = NULL;
    NSData *result = nil;
    __attribute__((objc_precise_lifetime)) NSData *pin = fingerprint;
    if (ctx && client && key && BureauTLSHybrid(ctx) &&
        SSL_CTX_use_certificate(ctx, client) && SSL_CTX_use_PrivateKey(ctx, key) && SSL_CTX_check_private_key(ctx)) {
        SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);
        SSL_CTX_set_cert_verify_callback(ctx, BureauVerifyFingerprint, (__bridge void *)pin);
        tls = SSL_new(ctx);
    }
    if (tls && BureauSelectIdentity(tls, pin) && SSL_set_fd(tls, fd) && BureauTLSConnect(tls)) {
        X509 *peer = SSL_get1_peer_certificate(tls);
        unsigned char *der = NULL;
        int length = peer ? i2d_X509(peer, &der) : 0;
        if (length > 0) result = [NSData dataWithBytes:der length:(NSUInteger)length];
        OPENSSL_free(der); X509_free(peer);
    }
    SSL_free(tls); SSL_CTX_free(ctx); X509_free(client); EVP_PKEY_free(key);
    BIO_free(certBio); BIO_free(keyBio); close(fd);
    return result;
}

BOOL BureauCompanionReachable(NSString *address, unsigned short port, NSData *certificate) {
    return certificate.length && [BureauNativeCertificate(address, port, BureauCertificateHash(certificate)) isEqual:certificate];
}

// Association v3 (companion docs/collage.md, « Première association native »): while the engine
// request waits, this app proves on the channel that it saw the QR code. HMAC-SHA-256 of the key
// drawn from the secret (libs/acciocode, Argon2id) over this connection's TLS exporter, role 'A';
// the PC answers with its own, role 'P', only after approving the request of this certificate.
static const char BureauAssocLabel[] = "EXPORTER-Accio-association-v3";
static const char BureauAssocContext[] = "Accio PC association 3 preuve"; // with its final NUL

static BOOL BureauAssociationMAC(NSData *key, uint8_t role, const uint8_t exporter[32], uint8_t out[32]) {
    uint8_t message[sizeof(BureauAssocContext) + 1 + 32];
    memcpy(message, BureauAssocContext, sizeof(BureauAssocContext));
    message[sizeof(BureauAssocContext)] = role;
    memcpy(message + sizeof(BureauAssocContext) + 1, exporter, 32);
    size_t length = 0;
    return key.length == 32 &&
        EVP_Q_mac(NULL, "HMAC", NULL, "SHA256", NULL, key.bytes, 32, message, sizeof(message), out, 32, &length) != NULL &&
        length == 32;
}

NSData *BureauAssociationProve(NSString *address, unsigned short port, NSData *fingerprint, NSData *key,
                               BOOL *refused, BOOL *pinnedNow) {
    if (refused) *refused = NO;
    if (pinnedNow) *pinnedNow = NO;
    if (fingerprint.length != 32 || key.length != 32) return nil;
    NSData *cert = [AccioIdentite certificat], *keyData = [AccioIdentite cle];
    if (!cert.length || !keyData.length) return nil;
    // The PC may wait a few seconds for the engine request before it answers
    int fd = BureauConnect(address, port, 12);
    if (fd < 0) return nil;
    BIO *certBio = BIO_new_mem_buf(cert.bytes, (int)cert.length);
    BIO *keyBio = BIO_new_mem_buf(keyData.bytes, (int)keyData.length);
    X509 *client = certBio ? PEM_read_bio_X509(certBio, NULL, NULL, NULL) : NULL;
    EVP_PKEY *clientKey = keyBio ? PEM_read_bio_PrivateKey(keyBio, NULL, NULL, NULL) : NULL;
    SSL_CTX *ctx = SSL_CTX_new(TLS_client_method());
    SSL *tls = NULL;
    NSData *result = nil;
    __attribute__((objc_precise_lifetime)) NSData *pin = fingerprint;
    if (ctx && client && clientKey && BureauTLSHybrid(ctx) &&
        SSL_CTX_use_certificate(ctx, client) && SSL_CTX_use_PrivateKey(ctx, clientKey) && SSL_CTX_check_private_key(ctx)) {
        SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);
        SSL_CTX_set_cert_verify_callback(ctx, BureauVerifyFingerprint, (__bridge void *)pin);
        tls = SSL_new(ctx);
    }
    if (tls && BureauSelectIdentity(tls, pin) && SSL_set_fd(tls, fd) && BureauTLSConnect(tls)) {
        X509 *peer = SSL_get1_peer_certificate(tls);
        unsigned char *der = NULL;
        int length = peer ? i2d_X509(peer, &der) : 0;
        NSData *serverCert = length > 0 ? [NSData dataWithBytes:der length:(NSUInteger)length] : nil;
        OPENSSL_free(der); X509_free(peer);
        BOOL known = serverCert && BureauHostPQPin(serverCert) != nil;
        uint8_t exporter[32], proof[32], expected[32];
        if (serverCert && SSL_export_keying_material(tls, exporter, sizeof(exporter), BureauAssocLabel,
                                                     strlen(BureauAssocLabel), NULL, 0, 0) == 1 &&
            BureauPQExchange(tls, serverCert) && BureauAssociationMAC(key, 'A', exporter, proof)) {
            char line[12 + 64 + 2] = "ACCIOASSOC3 ";
            for (int i = 0; i < 32; i++) snprintf(line + 12 + 2 * i, 3, "%02x", proof[i]);
            line[12 + 64] = '\n';
            char reply[96];
            size_t used = 0;
            BOOL complete = NO;
            if (SSL_write(tls, line, 12 + 64 + 1) == 12 + 64 + 1) {
                while (used < sizeof(reply) && SSL_read(tls, reply + used, 1) == 1) {
                    if (reply[used] == '\n') { complete = YES; break; }
                    used++;
                }
            }
            uint8_t received[32];
            BOOL readable = complete && used == 12 + 64 && memcmp(reply, "ACCIOASSOC3 ", 12) == 0;
            for (int i = 0; readable && i < 32; i++) {
                unsigned int byte = 0;
                char pair[3] = {reply[12 + 2 * i], reply[13 + 2 * i], 0};
                readable = isxdigit((unsigned char)pair[0]) && isxdigit((unsigned char)pair[1]) && sscanf(pair, "%2x", &byte) == 1;
                received[i] = (uint8_t)byte;
            }
            if (readable && BureauAssociationMAC(key, 'P', exporter, expected) && CRYPTO_memcmp(received, expected, 32) == 0) {
                result = serverCert;
                if (pinnedNow) *pinnedNow = !known;
                BureauDiagEvent(@"assoc_pc_prouve", nil);
            } else if (complete) {
                // A refusal, or a PC that cannot prove it saw the QR code: never kept
                if (refused) *refused = YES;
                BureauDiagEvent(readable ? @"assoc_pc_preuve_fausse" : @"assoc_refus", nil);
            }
            OPENSSL_cleanse(proof, sizeof(proof));
            OPENSSL_cleanse(expected, sizeof(expected));
        }
        if (!result && serverCert && !known) BureauHostPQForget(serverCert);
    }
    SSL_free(tls); SSL_CTX_free(ctx); X509_free(client); EVP_PKEY_free(clientKey);
    BIO_free(certBio); BIO_free(keyBio); close(fd);
    return result;
}

NSData *BureauHelperExchange(NSString *address, unsigned short port, NSData *serverCert, NSData *payload, BOOL textReply, double timeoutSeconds) {
    if (!serverCert.length || !payload.length || payload.length > 4 * 1024 * 1024 + 32) return nil;
    NSData *clientData = [AccioIdentite certificat];
    NSData *keyData = [AccioIdentite cle];
    if (!clientData.length || !keyData.length) return nil;
    int fd = BureauConnect(address, port, timeoutSeconds);
    if (fd < 0) return nil;
    SSL_CTX *ctx = SSL_CTX_new(TLS_client_method());
    BIO *certBio = BIO_new_mem_buf(clientData.bytes, (int)clientData.length);
    BIO *keyBio = BIO_new_mem_buf(keyData.bytes, (int)keyData.length);
    X509 *client = certBio ? PEM_read_bio_X509(certBio, NULL, NULL, NULL) : NULL;
    EVP_PKEY *key = keyBio ? PEM_read_bio_PrivateKey(keyBio, NULL, NULL, NULL) : NULL;
    SSL *tls = NULL;
    NSData *result = nil;
    // Keep the pinned NSData alive for the complete SSL handshake.
    __attribute__((objc_precise_lifetime)) NSData *pin = serverCert;
    if (ctx && client && key && BureauTLSHybrid(ctx) &&
        SSL_CTX_use_certificate(ctx, client) && SSL_CTX_use_PrivateKey(ctx, key) && SSL_CTX_check_private_key(ctx)) {
        SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);
        SSL_CTX_set_cert_verify_callback(ctx, BureauVerifyPeer, (__bridge void *)pin);
        tls = SSL_new(ctx);
    }
    if (tls && BureauSelectIdentity(tls, BureauCertificateHash(pin)) && SSL_set_fd(tls, fd) && BureauSecureConnect(tls, pin) &&
        SSL_write(tls, payload.bytes, (int)payload.length) == (int)payload.length) {
        char line[48];
        size_t used = 0;
        while (used + 1 < sizeof(line) && SSL_read(tls, line + used, 1) == 1) {
            if (line[used] != '\n') { used++; continue; }
            line[used] = 0;
            if (!textReply) {
                result = [NSData dataWithBytes:line length:used];
            } else {
                unsigned long length;
                char extra;
                if (sscanf(line, "MBTEXT %lu%c", &length, &extra) == 1 && length <= 4 * 1024 * 1024) {
                    NSMutableData *body = [NSMutableData dataWithLength:length];
                    size_t got = 0;
                    while (got < length) {
                        int n = SSL_read(tls, (uint8_t *)body.mutableBytes + got, (int)(length - got));
                        if (n <= 0) break;
                        got += n;
                    }
                    if (got == length) result = body;
                }
            }
            break;
        }
    }
    SSL_free(tls);
    SSL_CTX_free(ctx);
    X509_free(client);
    EVP_PKEY_free(key);
    BIO_free(certBio);
    BIO_free(keyBio);
    close(fd);
    return result;
}

NSString *BureauHelperRequest(NSString *address, unsigned short port, NSData *serverCert, NSData *payload, double timeoutSeconds) {
    NSData *reply = BureauHelperExchange(address, port, serverCert, payload, NO, timeoutSeconds);
    return reply ? [[NSString alloc] initWithData:reply encoding:NSUTF8StringEncoding] : nil;
}

#import "BureauCanal.h"

// Manual code (companion docs/collage.md, « Code manuel d'association »). This app does not know
// the PC's certificate yet: hybrid TLS with this app's device certificate, the PC's certificate
// taken as it comes (its handshake signature is still checked) and trusted only once the PC has
// proved the code. The PC sends a salt, deriveKey draws the key from the code and that salt
// (libs/acciocode, Argon2id), and both proofs are HMAC-SHA-256 over this connection's TLS
// exporter, as in the association v3. The PC then sends what its QR code carries.
static const char BureauCodeLabel[] = "EXPORTER-Accio-code-v2";
static const char BureauCodePrefix[] = "ACCIOCODE2 ";

static int BureauCodeAnyPC(X509_STORE_CTX *store, void *context) {
    (void)context;
    return X509_STORE_CTX_get0_cert(store) != NULL;
}

// One line without its '\n'; NO when cut, too long or absent.
static BOOL BureauCodeLine(SSL *tls, NSMutableData *line, size_t limit) {
    char byte = 0;
    line.length = 0;
    while (line.length <= limit && SSL_read(tls, &byte, 1) == 1) {
        if (byte == '\n') return YES;
        [line appendBytes:&byte length:1];
    }
    return NO;
}

static BOOL BureauCodeHex(NSData *line, size_t offset, uint8_t *out, size_t count) {
    const char *text = line.bytes;
    if (line.length != offset + 2 * count) return NO;
    for (size_t i = 0; i < count; i++) {
        unsigned int byte = 0;
        char pair[3] = {text[offset + 2 * i], text[offset + 2 * i + 1], 0};
        if (!isxdigit((unsigned char)pair[0]) || !isxdigit((unsigned char)pair[1]) || sscanf(pair, "%2x", &byte) != 1) return NO;
        out[i] = (uint8_t)byte;
    }
    return YES;
}

// "ACCIOCODE2 aucun | faux <n> | annule | refus": the PC's answer, or -1 for anything else.
static int BureauCodeRefusal(NSData *line, uint32_t *remaining) {
    const size_t start = sizeof(BureauCodePrefix) - 1;
    if (line.length <= start || memcmp(line.bytes, BureauCodePrefix, start) != 0) return -1;
    NSString *rest = [[NSString alloc] initWithBytes:(const char *)line.bytes + start length:line.length - start
                                            encoding:NSASCIIStringEncoding];
    if ([rest isEqual:@"aucun"]) return BureauCodeNone;
    if ([rest isEqual:@"annule"]) return BureauCodeCancelled;
    if ([rest isEqual:@"refus"]) return BureauCodeUnreadable;
    if ([rest hasPrefix:@"faux "] && rest.length > 5 && rest.length <= 7) {
        NSString *count = [rest substringFromIndex:5];
        if ([count rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location != NSNotFound) return -1;
        if (remaining) *remaining = (uint32_t)count.intValue;
        return BureauCodeWrong;
    }
    return -1;
}

BureauCodeResult BureauManualCode(NSString *address, unsigned short port,
                                  BOOL (^deriveKey)(const uint8_t salt[16], uint8_t key[32]),
                                  NSData **content, uint32_t *remaining) {
    if (content) *content = nil;
    if (remaining) *remaining = 0;
    NSData *cert = [AccioIdentite certificat], *keyData = [AccioIdentite cle];
    if (!cert.length || !keyData.length || !deriveKey) return BureauCodeNetwork;
    // Argon2id on the PC and here: the companion allows 30 s per read
    int fd = BureauConnect(address, port, 30);
    if (fd < 0) return BureauCodeNetwork;
    BIO *certBio = BIO_new_mem_buf(cert.bytes, (int)cert.length);
    BIO *keyBio = BIO_new_mem_buf(keyData.bytes, (int)keyData.length);
    X509 *client = certBio ? PEM_read_bio_X509(certBio, NULL, NULL, NULL) : NULL;
    EVP_PKEY *clientKey = keyBio ? PEM_read_bio_PrivateKey(keyBio, NULL, NULL, NULL) : NULL;
    SSL_CTX *ctx = SSL_CTX_new(TLS_client_method());
    SSL *tls = NULL;
    BureauCodeResult result = BureauCodeNetwork;
    if (ctx && client && clientKey && BureauTLSHybrid(ctx) &&
        SSL_CTX_use_certificate(ctx, client) && SSL_CTX_use_PrivateKey(ctx, clientKey) && SSL_CTX_check_private_key(ctx)) {
        SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);
        SSL_CTX_set_cert_verify_callback(ctx, BureauCodeAnyPC, NULL);
        tls = SSL_new(ctx);
    }
    if (tls && SSL_set_fd(tls, fd) && BureauTLSConnect(tls)) {
        X509 *peer = SSL_get1_peer_certificate(tls);
        unsigned char *der = NULL;
        int length = peer ? i2d_X509(peer, &der) : 0;
        NSData *serverCert = length > 0 ? [NSData dataWithBytes:der length:(NSUInteger)length] : nil;
        OPENSSL_free(der); X509_free(peer);
        BOOL known = serverCert && BureauHostPQPin(serverCert) != nil;
        uint8_t exporter[32], salt[16], keyBytes[32], proof[32], expected[32];
        NSData *key = [NSData dataWithBytesNoCopy:keyBytes length:sizeof(keyBytes) freeWhenDone:NO];
        NSMutableData *line = [NSMutableData data];
        const size_t start = sizeof(BureauCodePrefix) - 1;
        if (serverCert && SSL_export_keying_material(tls, exporter, sizeof(exporter), BureauCodeLabel,
                                                     strlen(BureauCodeLabel), NULL, 0, 0) == 1 &&
            BureauPQExchange(tls, serverCert) && SSL_write(tls, "ACCIOCODE2\n", 11) == 11 &&
            BureauCodeLine(tls, line, 96)) {
            int refusal = BureauCodeRefusal(line, remaining);
            if (refusal >= 0) {
                result = (BureauCodeResult)refusal;
            } else if (!BureauCodeHex(line, start, salt, sizeof(salt)) || !deriveKey(salt, keyBytes)) {
                result = BureauCodeUnreadable;
            } else if (BureauAssociationMAC(key, 'A', exporter, proof)) {
                char out[11 + 64 + 2] = "ACCIOCODE2 ";
                for (int i = 0; i < 32; i++) snprintf(out + 11 + 2 * i, 3, "%02x", proof[i]);
                out[11 + 64] = '\n';
                result = BureauCodeUnreadable;
                if (SSL_write(tls, out, 11 + 64 + 1) != 11 + 64 + 1 || !BureauCodeLine(tls, line, 96)) {
                    result = BureauCodeNetwork;
                } else if ((refusal = BureauCodeRefusal(line, remaining)) >= 0) {
                    result = (BureauCodeResult)refusal;
                } else if (!BureauCodeHex(line, start, proof, sizeof(proof)) ||
                           !BureauAssociationMAC(key, 'P', exporter, expected) || CRYPTO_memcmp(proof, expected, 32) != 0) {
                    // Nothing from a PC that cannot prove the code
                    result = BureauCodeWrongPC;
                    BureauDiagEvent(@"code_pc_preuve_fausse", nil);
                } else if (!BureauCodeLine(tls, line, 4096)) {
                    result = BureauCodeNetwork;
                } else {
                    if (content) *content = [line copy];
                    result = BureauCodeReceived;
                }
            }
            OPENSSL_cleanse(keyBytes, sizeof(keyBytes));
            OPENSSL_cleanse(proof, sizeof(proof));
            OPENSSL_cleanse(expected, sizeof(expected));
        }
        if (result != BureauCodeReceived && serverCert && !known) BureauHostPQForget(serverCert);
    }
    SSL_free(tls); SSL_CTX_free(ctx); X509_free(client); EVP_PKEY_free(clientKey);
    BIO_free(certBio); BIO_free(keyBio); close(fd);
    return result;
}

// Owner key (companion docs/collage.md, « Clé de propriétaire (ACCIOPROP1) »). Signatures are pure
// ML-DSA-87 without FIPS 204 context over "Accio PC proprietaire v1\0" ‖ act ‖ a ‖ b (32 bytes
// each). One request per hybrid TLS connection, after the ACCIOPQ1 proof of both ends; acts other
// than the attestation are bound to the connection by its TLS exporter.
#include <openssl/core_names.h>
#include <openssl/params.h>

static const char BureauOwnerLabel[] = "EXPORTER-Accio-proprietaire-v1";
static const char BureauOwnerContext[] = "Accio PC proprietaire v1"; // signed with its final NUL
enum { BureauOwnerPublicSize = 2592 };

// ML-DSA-87 key of a 32-byte seed (FIPS 204 KeyGen_internal), as aws-lc does on the PC.
static EVP_PKEY *BureauOwnerKey(NSData *seed) {
    if (seed.length != 32) return NULL;
    uint8_t bytes[32];
    memcpy(bytes, seed.bytes, sizeof(bytes));
    OSSL_PARAM params[2] = {
        OSSL_PARAM_construct_octet_string(OSSL_PKEY_PARAM_ML_DSA_SEED, bytes, sizeof(bytes)),
        OSSL_PARAM_construct_end(),
    };
    EVP_PKEY_CTX *ctx = EVP_PKEY_CTX_new_from_name(NULL, "ML-DSA-87", NULL);
    EVP_PKEY *key = NULL;
    if (!ctx || EVP_PKEY_keygen_init(ctx) != 1 || EVP_PKEY_CTX_set_params(ctx, params) != 1 ||
        EVP_PKEY_generate(ctx, &key) != 1) {
        EVP_PKEY_free(key);
        key = NULL;
    }
    EVP_PKEY_CTX_free(ctx);
    OPENSSL_cleanse(bytes, sizeof(bytes));
    return key;
}

static NSData *BureauOwnerPublic(EVP_PKEY *key) {
    NSMutableData *raw = [NSMutableData dataWithLength:BureauOwnerPublicSize];
    size_t length = raw.length;
    if (!key || EVP_PKEY_get_raw_public_key(key, raw.mutableBytes, &length) != 1 || length != BureauOwnerPublicSize) return nil;
    return raw;
}

static NSData *BureauOwnerMessage(uint8_t act, const uint8_t a[32], const uint8_t b[32]) {
    NSMutableData *message = [NSMutableData dataWithBytes:BureauOwnerContext length:sizeof(BureauOwnerContext)];
    [message appendBytes:&act length:1];
    [message appendBytes:a length:32];
    [message appendBytes:b length:32];
    return message;
}

static NSData *BureauOwnerSign(EVP_PKEY *key, uint8_t act, const uint8_t a[32], const uint8_t b[32]) {
    EVP_MD_CTX *ctx = EVP_MD_CTX_new();
    NSMutableData *signature = [NSMutableData dataWithLength:BureauPQSignature];
    size_t length = signature.length;
    NSData *message = BureauOwnerMessage(act, a, b);
    BOOL signed_ = key && ctx && EVP_DigestSignInit_ex(ctx, NULL, NULL, NULL, NULL, key, NULL) == 1 &&
        EVP_DigestSign(ctx, signature.mutableBytes, &length, message.bytes, message.length) == 1 &&
        length == BureauPQSignature;
    EVP_MD_CTX_free(ctx);
    return signed_ ? signature : nil;
}

static BOOL BureauOwnerVerify(NSData *publicKey, uint8_t act, const uint8_t a[32], const uint8_t b[32], NSData *signature) {
    EVP_PKEY *key = publicKey.length == BureauOwnerPublicSize ?
        EVP_PKEY_new_raw_public_key_ex(NULL, "ML-DSA-87", NULL, publicKey.bytes, publicKey.length) : NULL;
    EVP_MD_CTX *ctx = EVP_MD_CTX_new();
    NSData *message = BureauOwnerMessage(act, a, b);
    BOOL valid = key && ctx && signature.length == BureauPQSignature &&
        EVP_DigestVerifyInit_ex(ctx, NULL, NULL, NULL, NULL, key, NULL) == 1 &&
        EVP_DigestVerify(ctx, signature.bytes, signature.length, message.bytes, message.length) == 1;
    EVP_MD_CTX_free(ctx);
    EVP_PKEY_free(key);
    return valid;
}

static NSString *BureauOwnerHex(NSData *data) {
    NSMutableString *text = [NSMutableString stringWithCapacity:data.length * 2];
    for (NSUInteger i = 0; i < data.length; i++) [text appendFormat:@"%02x", ((const uint8_t *)data.bytes)[i]];
    return text;
}

static NSData *BureauDeviceHash(X509 *client) {
    unsigned char *der = NULL;
    int length = client ? i2d_X509(client, &der) : 0;
    NSData *hash = length > 0 ? BureauCertificateHash([NSData dataWithBytes:der length:(NSUInteger)length]) : nil;
    OPENSSL_free(der);
    return hash;
}

NSData *BureauFingerprint(NSData *certificate) {
    return BureauCertificateHash(certificate);
}

NSData *BureauDeviceFingerprint(void) {
    NSData *cert = [AccioIdentite certificat];
    BIO *bio = cert.length ? BIO_new_mem_buf(cert.bytes, (int)cert.length) : NULL;
    X509 *client = bio ? PEM_read_bio_X509(bio, NULL, NULL, NULL) : NULL;
    NSData *hash = BureauDeviceHash(client);
    X509_free(client);
    BIO_free(bio);
    return hash;
}

NSData *BureauOwnerIdentifier(NSData *seed) {
    EVP_PKEY *key = BureauOwnerKey(seed);
    NSData *publicKey = BureauOwnerPublic(key);
    EVP_PKEY_free(key);
    return BureauCertificateHash(publicKey);
}

// What a request does once connected: the PC's channel certificate, the owner exporter of this
// connection and this app's device fingerprint.
typedef BureauOwnerResult (^BureauOwnerExchange)(SSL *tls, NSData *serverCert, const uint8_t exporter[32], NSData *device);

// One owner request: hybrid TLS with this app's device certificate, the PC pinned by serverCert
// or, when nil (a PC not paired yet), taken as it comes (its handshake signature still checked)
// and trusted only through the owner's attestation; then the hybrid proof of both ends. The PC's
// ML-DSA-87 key seen first here is forgotten unless the request succeeds.
static BureauOwnerResult BureauOwnerRequest(NSString *address, unsigned short port, NSData *serverCert,
                                            double timeoutSeconds, BureauOwnerExchange exchange) {
    NSData *cert = [AccioIdentite certificat], *keyData = [AccioIdentite cle];
    if (!cert.length || !keyData.length) return BureauOwnerUnreadable;
    int fd = BureauConnect(address, port, timeoutSeconds);
    if (fd < 0) return BureauOwnerNetwork;
    BIO *certBio = BIO_new_mem_buf(cert.bytes, (int)cert.length);
    BIO *keyBio = BIO_new_mem_buf(keyData.bytes, (int)keyData.length);
    X509 *client = certBio ? PEM_read_bio_X509(certBio, NULL, NULL, NULL) : NULL;
    EVP_PKEY *clientKey = keyBio ? PEM_read_bio_PrivateKey(keyBio, NULL, NULL, NULL) : NULL;
    NSData *device = BureauDeviceHash(client);
    SSL_CTX *ctx = SSL_CTX_new(TLS_client_method());
    SSL *tls = NULL;
    BureauOwnerResult result = BureauOwnerNetwork;
    __attribute__((objc_precise_lifetime)) NSData *pin = serverCert;
    if (ctx && client && clientKey && device && BureauTLSHybrid(ctx) &&
        SSL_CTX_use_certificate(ctx, client) && SSL_CTX_use_PrivateKey(ctx, clientKey) && SSL_CTX_check_private_key(ctx)) {
        SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);
        if (pin) SSL_CTX_set_cert_verify_callback(ctx, BureauVerifyPeer, (__bridge void *)pin);
        else SSL_CTX_set_cert_verify_callback(ctx, BureauCodeAnyPC, NULL);
        tls = SSL_new(ctx);
    }
    if (tls && (!pin || BureauSelectIdentity(tls, BureauCertificateHash(pin))) && SSL_set_fd(tls, fd) &&
        BureauTLSConnect(tls)) {
        X509 *peer = SSL_get1_peer_certificate(tls);
        unsigned char *der = NULL;
        int length = peer ? i2d_X509(peer, &der) : 0;
        NSData *actual = length > 0 ? [NSData dataWithBytes:der length:(NSUInteger)length] : nil;
        OPENSSL_free(der); X509_free(peer);
        BOOL known = actual && BureauHostPQPin(actual) != nil;
        uint8_t exporter[32];
        if (actual && (!pin || [actual isEqual:pin]) && BureauPQExchange(tls, actual) &&
            SSL_export_keying_material(tls, exporter, sizeof(exporter), BureauOwnerLabel, strlen(BureauOwnerLabel),
                                       NULL, 0, 0) == 1) {
            result = exchange(tls, actual, exporter, device);
        }
        if (result != BureauOwnerDone && !pin && actual && !known) BureauHostPQForget(actual);
    }
    SSL_free(tls); SSL_CTX_free(ctx); X509_free(client); EVP_PKEY_free(clientKey);
    BIO_free(certBio); BIO_free(keyBio); close(fd);
    return result;
}

static BOOL BureauOwnerSend(SSL *tls, NSString *line, NSArray<NSData *> *parts) {
    NSMutableData *out = [[line dataUsingEncoding:NSASCIIStringEncoding] mutableCopy];
    for (NSData *part in parts) [out appendData:part];
    return out.length && out.length <= INT_MAX && SSL_write(tls, out.bytes, (int)out.length) == (int)out.length;
}

// "ACCIOPROP1 <answer>": the answer, nil when cut or anything else.
static NSString *BureauOwnerAnswer(SSL *tls) {
    NSMutableData *line = [NSMutableData data];
    if (!BureauCodeLine(tls, line, 96)) return nil;
    NSString *text = [[NSString alloc] initWithData:line encoding:NSASCIIStringEncoding];
    return [text hasPrefix:@"ACCIOPROP1 "] ? [text substringFromIndex:11] : nil;
}

static BureauOwnerResult BureauOwnerStatus(NSString *answer) {
    if ([answer isEqual:@"ok"]) return BureauOwnerDone;
    if ([answer isEqual:@"refus"]) return BureauOwnerRefused;
    if ([answer isEqual:@"inconnu"]) return BureauOwnerUnknown;
    if ([answer isEqual:@"retire"]) return BureauOwnerRemoved;
    return answer ? BureauOwnerUnreadable : BureauOwnerNetwork;
}

// The PC's identity as the owner attests it: SHA-256 of the ML-DSA-87 certificate it proved on this
// connection, SHA-256 of its channel certificate (the engine's).
static BOOL BureauOwnerAttested(NSData *serverCert, NSData **pq, NSData **engine) {
    *pq = BureauHostPQPin(serverCert);
    *engine = BureauCertificateHash(serverCert);
    return *pq && *engine;
}

BureauOwnerResult BureauOwnerRegister(NSString *address, unsigned short port, NSData *serverCert, NSData *seed) {
    EVP_PKEY *key = BureauOwnerKey(seed);
    NSData *publicKey = BureauOwnerPublic(key);
    BureauOwnerResult result = BureauOwnerUnreadable;
    if (serverCert.length && publicKey) {
        result = BureauOwnerRequest(address, port, serverCert, 10, ^BureauOwnerResult(SSL *tls, NSData *pc, const uint8_t *exporter, NSData *device) {
            (void)exporter; (void)device;
            NSData *pq = nil, *engine = nil;
            if (!BureauOwnerAttested(pc, &pq, &engine)) return BureauOwnerUnreadable;
            NSData *attestation = BureauOwnerSign(key, 'P', pq.bytes, engine.bytes);
            if (!attestation) return BureauOwnerUnreadable;
            NSString *line = [NSString stringWithFormat:@"ACCIOPROP1 enregistrer %u\n", (unsigned)(publicKey.length + attestation.length)];
            if (!BureauOwnerSend(tls, line, @[publicKey, attestation])) return BureauOwnerNetwork;
            return BureauOwnerStatus(BureauOwnerAnswer(tls));
        });
    }
    EVP_PKEY_free(key);
    if (result == BureauOwnerDone) BureauDiagEvent(@"proprietaire_enregistre", nil);
    return result;
}

BureauOwnerResult BureauOwnerFind(NSString *address, unsigned short port, NSData *seed,
                                  NSString **name, NSData **certificate) {
    if (name) *name = nil;
    if (certificate) *certificate = nil;
    EVP_PKEY *key = BureauOwnerKey(seed);
    NSData *publicKey = BureauOwnerPublic(key);
    EVP_PKEY_free(key);
    NSData *owner = BureauCertificateHash(publicKey);
    if (!owner) return BureauOwnerUnreadable;
    __block NSString *foundName = nil;
    __block NSData *found = nil;
    BureauOwnerResult result = BureauOwnerRequest(address, port, nil, 10, ^BureauOwnerResult(SSL *tls, NSData *pc, const uint8_t *exporter, NSData *device) {
        (void)exporter; (void)device;
        if (!BureauOwnerSend(tls, [NSString stringWithFormat:@"ACCIOPROP1 attestation %@\n", BureauOwnerHex(owner)], @[])) {
            return BureauOwnerNetwork;
        }
        NSString *answer = BureauOwnerAnswer(tls);
        if (![answer isEqual:[NSString stringWithFormat:@"attestation %d", BureauPQSignature]]) return BureauOwnerStatus(answer);
        NSMutableData *attestation = [NSMutableData dataWithLength:BureauPQSignature];
        NSMutableData *line = [NSMutableData data];
        if (!BureauSSLReadAll(tls, attestation.mutableBytes, attestation.length) || !BureauCodeLine(tls, line, 4096)) {
            return BureauOwnerNetwork;
        }
        NSDictionary *about = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
        NSString *pcName = [about isKindOfClass:NSDictionary.class] ? about[@"nom"] : nil;
        NSString *fingerprint = [about isKindOfClass:NSDictionary.class] ? about[@"empreinte"] : nil;
        NSData *pq = nil, *engine = nil;
        if (![fingerprint isKindOfClass:NSString.class]) return BureauOwnerUnreadable;
        // Never a PC the owner did not attest, or the attestation of another PC
        if (!BureauOwnerAttested(pc, &pq, &engine) || ![fingerprint.lowercaseString isEqual:BureauOwnerHex(engine)] ||
            !BureauOwnerVerify(publicKey, 'P', pq.bytes, engine.bytes, attestation)) {
            BureauDiagEvent(@"proprietaire_attestation_fausse", nil);
            return BureauOwnerWrongPC;
        }
        foundName = [pcName isKindOfClass:NSString.class] && pcName.length ? pcName : nil;
        found = pc;
        return BureauOwnerDone;
    });
    if (result == BureauOwnerDone) {
        if (name) *name = foundName;
        if (certificate) *certificate = found;
    }
    return result;
}

BureauOwnerResult BureauOwnerAdmit(NSString *address, unsigned short port, NSData *serverCert, NSData *seed) {
    EVP_PKEY *key = BureauOwnerKey(seed);
    NSData *owner = BureauCertificateHash(BureauOwnerPublic(key));
    BureauOwnerResult result = BureauOwnerUnreadable;
    // The PC waits up to 8 s for the engine request before it answers
    if (serverCert.length && owner) {
        result = BureauOwnerRequest(address, port, serverCert, 15, ^BureauOwnerResult(SSL *tls, NSData *pc, const uint8_t *exporter, NSData *device) {
            (void)pc;
            NSData *signature = BureauOwnerSign(key, 'A', exporter, device.bytes);
            if (!signature) return BureauOwnerUnreadable;
            NSString *line = [NSString stringWithFormat:@"ACCIOPROP1 admettre %@ %u\n", BureauOwnerHex(owner), (unsigned)signature.length];
            if (!BureauOwnerSend(tls, line, @[signature])) return BureauOwnerNetwork;
            return BureauOwnerStatus(BureauOwnerAnswer(tls));
        });
    }
    EVP_PKEY_free(key);
    BureauDiagEvent(@"proprietaire_admission", @{@"r": @(result)});
    return result;
}

BureauOwnerResult BureauOwnerDevices(NSString *address, unsigned short port, NSData *serverCert, NSData *seed,
                                     NSArray<NSDictionary *> **devices) {
    if (devices) *devices = nil;
    NSData *owner = BureauOwnerIdentifier(seed);
    if (!serverCert.length || !owner) return BureauOwnerUnreadable;
    __block NSArray *list = nil;
    BureauOwnerResult result = BureauOwnerRequest(address, port, serverCert, 10, ^BureauOwnerResult(SSL *tls, NSData *pc, const uint8_t *exporter, NSData *device) {
        (void)pc; (void)exporter; (void)device;
        if (!BureauOwnerSend(tls, [NSString stringWithFormat:@"ACCIOPROP1 appareils %@\n", BureauOwnerHex(owner)], @[])) {
            return BureauOwnerNetwork;
        }
        NSString *answer = BureauOwnerAnswer(tls);
        if (![answer hasPrefix:@"appareils "]) return BureauOwnerStatus(answer);
        NSString *size = [answer substringFromIndex:10];
        if (!size.length || size.length > 6 ||
            [size rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location != NSNotFound) {
            return BureauOwnerUnreadable;
        }
        if (size.integerValue > 64 * 1024) return BureauOwnerUnreadable;
        NSMutableData *body = [NSMutableData dataWithLength:(NSUInteger)size.integerValue];
        if (!BureauSSLReadAll(tls, body.mutableBytes, body.length)) return BureauOwnerNetwork;
        NSArray *parsed = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
        if (![parsed isKindOfClass:NSArray.class]) return BureauOwnerUnreadable;
        NSMutableArray *kept = [NSMutableArray array];
        for (NSDictionary *entry in parsed) {
            if (![entry isKindOfClass:NSDictionary.class] || ![entry[@"id"] isKindOfClass:NSString.class] ||
                [entry[@"id"] length] != 64) continue;
            [kept addObject:entry];
        }
        list = kept;
        return BureauOwnerDone;
    });
    if (result == BureauOwnerDone && devices) *devices = list;
    return result;
}

BureauOwnerResult BureauOwnerRemove(NSString *address, unsigned short port, NSData *serverCert, NSData *seed,
                                    NSData *device) {
    EVP_PKEY *key = BureauOwnerKey(seed);
    NSData *owner = BureauCertificateHash(BureauOwnerPublic(key));
    BureauOwnerResult result = BureauOwnerUnreadable;
    if (serverCert.length && owner && device.length == 32) {
        result = BureauOwnerRequest(address, port, serverCert, 10, ^BureauOwnerResult(SSL *tls, NSData *pc, const uint8_t *exporter, NSData *mine) {
            (void)pc; (void)mine;
            NSData *signature = BureauOwnerSign(key, 'X', exporter, device.bytes);
            if (!signature) return BureauOwnerUnreadable;
            NSString *line = [NSString stringWithFormat:@"ACCIOPROP1 retirer %@ %@ %u\n", BureauOwnerHex(owner),
                              BureauOwnerHex(device), (unsigned)signature.length];
            if (!BureauOwnerSend(tls, line, @[signature])) return BureauOwnerNetwork;
            return BureauOwnerStatus(BureauOwnerAnswer(tls));
        });
    }
    EVP_PKEY_free(key);
    BureauDiagEvent(@"proprietaire_retrait", @{@"r": @(result)});
    return result;
}

BureauOwnerResult BureauOwnerReplace(NSString *address, unsigned short port, NSData *serverCert, NSData *seed,
                                     NSData *newSeed) {
    EVP_PKEY *key = BureauOwnerKey(seed), *newKey = BureauOwnerKey(newSeed);
    NSData *owner = BureauCertificateHash(BureauOwnerPublic(key));
    NSData *newPublic = BureauOwnerPublic(newKey);
    NSData *newOwner = BureauCertificateHash(newPublic);
    BureauOwnerResult result = BureauOwnerUnreadable;
    if (serverCert.length && owner && newOwner && ![owner isEqual:newOwner]) {
        result = BureauOwnerRequest(address, port, serverCert, 10, ^BureauOwnerResult(SSL *tls, NSData *pc, const uint8_t *exporter, NSData *device) {
            (void)device;
            NSData *pq = nil, *engine = nil;
            if (!BureauOwnerAttested(pc, &pq, &engine)) return BureauOwnerUnreadable;
            NSData *attestation = BureauOwnerSign(newKey, 'P', pq.bytes, engine.bytes);
            NSData *signature = BureauOwnerSign(key, 'R', exporter, newOwner.bytes);
            if (!attestation || !signature) return BureauOwnerUnreadable;
            NSString *line = [NSString stringWithFormat:@"ACCIOPROP1 remplacer %@ %u\n", BureauOwnerHex(owner),
                              (unsigned)(newPublic.length + attestation.length + signature.length)];
            if (!BureauOwnerSend(tls, line, @[newPublic, attestation, signature])) return BureauOwnerNetwork;
            return BureauOwnerStatus(BureauOwnerAnswer(tls));
        });
    }
    EVP_PKEY_free(key);
    EVP_PKEY_free(newKey);
    BureauDiagEvent(@"proprietaire_remplacement", @{@"r": @(result)});
    return result;
}

NSData *BureauNativePin(NSDictionary *transport) {
    if (![transport isKindOfClass:NSDictionary.class]) return nil;
    NSString *hex = transport[@"empreinte"];
    if (![hex isKindOfClass:NSString.class] || hex.length != 64) return nil;
    uint8_t bytes[32] = {0};
    for (NSUInteger i = 0; i < 64; i++) {
        unichar c = [hex characterAtIndex:i];
        unsigned value;
        if (c >= '0' && c <= '9') value = c - '0';
        else if (c >= 'a' && c <= 'f') value = c - 'a' + 10;
        else if (c >= 'A' && c <= 'F') value = c - 'A' + 10;
        else return nil;
        bytes[i / 2] = (uint8_t)((bytes[i / 2] << 4) | value);
    }
    return [NSData dataWithBytes:bytes length:sizeof(bytes)];
}

unsigned short BureauNativePort(NSDictionary *transport) {
    if (![transport isKindOfClass:NSDictionary.class] || ![transport[@"moteur"] isEqual:@"natif"]) return 0;
    NSNumber *version = transport[@"protocole"], *port = transport[@"port"];
    if (![version isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)version) == CFBooleanGetTypeID() ||
        ![version isEqual:@1]) return 0;
    if (![port isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)port) == CFBooleanGetTypeID() ||
        port.doubleValue != port.unsignedShortValue) return 0;
    return port.unsignedShortValue;
}

static NSTimeInterval BureauCanalNow(void) { return NSProcessInfo.processInfo.systemUptime; }
static const NSUInteger BureauCanalLimit = 64 * 1024;

static BOOL BureauCanalWrite(SSL *tls, NSData *data) {
    NSUInteger sent = 0;
    while (sent < data.length) {
        int n = SSL_write(tls, (const uint8_t *)data.bytes + sent, (int)(data.length - sent));
        if (n <= 0) return NO;
        sent += (NSUInteger)n;
    }
    return YES;
}

static NSData *BureauCanalJSON(NSDictionary *message) {
    if (![NSJSONSerialization isValidJSONObject:message]) return nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:message options:0 error:nil];
    if (!json || json.length >= BureauCanalLimit) return nil;
    NSMutableData *line = [json mutableCopy];
    [line appendBytes:"\n" length:1];
    return line;
}

// One worker owns SSL and closes its socket. Cancellation only shuts the socket down.
@interface BureauCanalWorker : NSObject
@property (nonatomic, readonly, copy) NSDictionary *definition;
@property (nonatomic, copy) void (^receive)(NSDictionary *);
- (instancetype)initWithDefinition:(NSDictionary *)definition;
- (void)run;
- (void)stop;
- (BOOL)isLive;
- (NSString *)activeAddress;
- (NSDictionary *)waitForState:(NSTimeInterval)timeout;
- (BOOL)enqueue:(NSDictionary *)message;
- (NSDictionary *)request:(NSDictionary *)message timeout:(NSTimeInterval)timeout;
@end

@implementation BureauCanalWorker {
    NSCondition *_lock;
    NSMutableArray<NSDictionary *> *_pending;
    BOOL _stopped;
    int _fd;
    int _wake[2];
    NSTimeInterval _lastSeen;
    NSString *_connectedAddress;
    NSDictionary *_state;
    NSMutableDictionary<NSNumber *, id> *_responses;
}
- (instancetype)initWithDefinition:(NSDictionary *)definition {
    if ((self = [super init])) {
        _wake[0] = _wake[1] = -1;
        if (pipe(_wake) != 0) return nil;
        if (_wake[0] >= FD_SETSIZE || fcntl(_wake[0], F_SETFL, O_NONBLOCK) < 0 ||
            fcntl(_wake[1], F_SETFL, O_NONBLOCK) < 0) return nil;
        _definition = [definition copy];
        _lock = [[NSCondition alloc] init];
        _pending = [NSMutableArray array];
        _responses = [NSMutableDictionary dictionary];
        _fd = -1;
    }
    return self;
}
- (void)dealloc {
    if (_wake[0] >= 0) close(_wake[0]);
    if (_wake[1] >= 0) close(_wake[1]);
}
- (void)stop {
    [_lock lock];
    _stopped = YES;
    _lastSeen = 0;
    _state = nil;
    [_pending removeAllObjects];
    [_responses removeAllObjects];
    if (_fd >= 0) shutdown(_fd, SHUT_RDWR);
    [_lock broadcast];
    [_lock unlock];
}
- (BOOL)isStopped {
    [_lock lock]; BOOL stopped = _stopped; [_lock unlock]; return stopped;
}
- (BOOL)isLive {
    [_lock lock];
    BOOL live = !_stopped && _lastSeen > 0 && BureauCanalNow() - _lastSeen < 12;
    [_lock unlock];
    return live;
}
- (NSString *)activeAddress {
    [_lock lock];
    NSString *address = !_stopped && _lastSeen > 0 && BureauCanalNow() - _lastSeen < 12 ? _connectedAddress : nil;
    [_lock unlock];
    return address;
}
- (BOOL)enqueue:(NSDictionary *)message {
    if (!BureauCanalJSON(message)) return NO;
    [_lock lock];
    BOOL accepted = !_stopped && _pending.count < 64;
    if (accepted) {
        [_pending addObject:@{@"message":[message copy], @"until":@(BureauCanalNow() + 30)}];
        // A full nonblocking pipe is already readable; one wake drains every queued command.
        (void)write(_wake[1], ".", 1);
    }
    [_lock unlock];
    return accepted;
}
- (NSDictionary *)waitForState:(NSTimeInterval)timeout {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(0, timeout)];
    [_lock lock];
    while (!_stopped && (!_state || BureauCanalNow() - _lastSeen >= 12) && deadline.timeIntervalSinceNow > 0) {
        [_lock waitUntilDate:deadline];
    }
    NSDictionary *state = !_stopped && _state && _lastSeen > 0 && BureauCanalNow() - _lastSeen < 12 ? _state : nil;
    [_lock unlock];
    return state;
}
- (NSDictionary *)request:(NSDictionary *)message timeout:(NSTimeInterval)timeout {
    if (!BureauCanalJSON(message) || ![message[@"id"] isKindOfClass:NSNumber.class]) return nil;
    NSNumber *identifier = message[@"id"];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(0, timeout)];
    [_lock lock];
    if (_stopped || !_state || _lastSeen <= 0 || BureauCanalNow() - _lastSeen >= 12 ||
        _pending.count >= 64 || _responses.count >= 16) { [_lock unlock]; return nil; }
    _responses[identifier] = NSNull.null;
    [_pending addObject:@{@"message":[message copy], @"until":@(BureauCanalNow() + MAX(0, timeout)), @"reply":@YES}];
    (void)write(_wake[1], ".", 1);
    while (!_stopped && _responses[identifier] == NSNull.null && deadline.timeIntervalSinceNow > 0) {
        [_lock waitUntilDate:deadline];
    }
    id response = _responses[identifier];
    [_responses removeObjectForKey:identifier];
    NSIndexSet *unsent = [_pending indexesOfObjectsPassingTest:^BOOL(NSDictionary *entry, NSUInteger index, BOOL *stop) {
        (void)index; (void)stop;
        return [entry[@"message"][@"id"] isEqual:identifier];
    }];
    [_pending removeObjectsAtIndexes:unsent];
    [_lock unlock];
    return [response isKindOfClass:NSDictionary.class] ? response : nil;
}
- (void)deliver:(NSDictionary *)message {
    id identifier = message[@"id"];
    [_lock lock];
    if ([identifier isKindOfClass:NSNumber.class] && _responses[identifier]) {
        _responses[identifier] = message;
        [_lock broadcast];
    }
    [_lock unlock];
    self.receive(message);
}
- (BOOL)sendPending:(SSL *)tls capabilities:(NSArray *)capabilities {
    [_lock lock];
    NSArray *pending = [_pending copy];
    [_pending removeAllObjects];
    [_lock unlock];
    BOOL connected = YES;
    for (NSDictionary *entry in pending) {
        NSDictionary *message = entry[@"message"];
        if ([entry[@"reply"] boolValue]) {
            [_lock lock]; BOOL waiting = _responses[message[@"id"]] != nil; [_lock unlock];
            if (!waiting) continue;
        }
        NSString *error = nil;
        if (!connected) error = @"canal_ferme";
        if ([entry[@"until"] doubleValue] < BureauCanalNow()) error = @"delai_depasse";
        if ([message[@"type"] isEqual:@"ecran.choix"] && ![capabilities containsObject:@"ecran_modes"])
            error = @"capacite_absente";
        if (error) {
            [self deliver:@{@"type":@"erreur", @"id":message[@"id"] ?: @0, @"erreur":error}];
        } else if (!BureauCanalWrite(tls, BureauCanalJSON(message))) {
            // A partially sent mutation is never replayed on another connection.
            [self deliver:@{@"type":@"erreur", @"id":message[@"id"] ?: @0, @"erreur":@"canal_ferme"}];
            connected = NO;
        }
    }
    return connected;
}
- (BOOL)exchange:(SSL *)tls socket:(int)fd {
    NSArray *offered = @[@"etat", @"ecran_modes", @"evenements_session"];
    NSMutableData *hello = [[@"ACCIO1\n" dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [hello appendData:BureauCanalJSON(@{@"type":@"bonjour", @"protocole":@1, @"protocole_min":@1,
        @"appli":NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"", @"capacites":offered})];
    if (!BureauCanalWrite(tls, hello)) return NO;
    NSArray *capabilities = nil;
    NSMutableData *buffer = [NSMutableData data];
    NSTimeInterval seen = BureauCanalNow(), ping = seen, partialSince = 0;
    while (![self isStopped]) {
      @autoreleasepool {
        NSTimeInterval now = BureauCanalNow();
        if (now - seen >= 12 || (partialSince && now - partialSince >= 10)) return NO;
        if (capabilities) {
            if (![self sendPending:tls capabilities:capabilities]) return NO;
            if (now - ping >= 5) {
                if (!BureauCanalWrite(tls, BureauCanalJSON(@{@"type":@"ping"}))) return NO;
                ping = now;
            }
        }
        if (!SSL_pending(tls)) {
            fd_set readable;
            FD_ZERO(&readable); FD_SET(fd, &readable); FD_SET(_wake[0], &readable);
            NSTimeInterval deadline = MIN(seen + 12, capabilities ? ping + 5 : seen + 12);
            if (partialSince) deadline = MIN(deadline, partialSince + 10);
            NSTimeInterval delay = MAX(0, deadline - now);
            struct timeval wait = {(long)delay, (int)((delay - (long)delay) * 1000000)};
            int ready = select(MAX(fd, _wake[0]) + 1, &readable, NULL, NULL, &wait);
            if (ready < 0 && errno == EINTR) continue;
            if (ready < 0) return NO;
            if (!ready) continue;
            if (FD_ISSET(_wake[0], &readable)) {
                char wake[64];
                while (read(_wake[0], wake, sizeof(wake)) > 0) {}
                if (!FD_ISSET(fd, &readable)) continue;
            }
        }
        uint8_t chunk[4096];
        int n = SSL_read(tls, chunk, sizeof(chunk));
        if (n <= 0) return NO;
        if (!buffer.length) partialSince = BureauCanalNow();
        [buffer appendBytes:chunk length:(NSUInteger)n];
        while (buffer.length) {
            const uint8_t *end = memchr(buffer.bytes, '\n', buffer.length);
            if (!end) break;
            NSUInteger count = (NSUInteger)(end - (const uint8_t *)buffer.bytes);
            if (count >= BureauCanalLimit) return NO;
            NSData *line = [buffer subdataWithRange:NSMakeRange(0, count)];
            [buffer replaceBytesInRange:NSMakeRange(0, count + 1) withBytes:NULL length:0];
            NSDictionary *message = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
            if (![message isKindOfClass:NSDictionary.class] || ![message[@"type"] isKindOfClass:NSString.class]) return NO;
            NSString *type = message[@"type"];
            if (!capabilities) {
                if ([type isEqual:@"mise_a_jour"] || [type isEqual:@"erreur"]) { self.receive(message); return NO; }
                id version = message[@"protocole"];
                if (![type isEqual:@"bonjour"] || ![version isKindOfClass:NSNumber.class] ||
                    CFGetTypeID((__bridge CFTypeRef)version) == CFBooleanGetTypeID() || ![version isEqual:@1]) return NO;
                NSArray *agreed = message[@"capacites"];
                if (![agreed isKindOfClass:NSArray.class]) return NO;
                for (id capability in agreed) if (![offered containsObject:capability]) return NO;
                if ([NSSet setWithArray:agreed].count != agreed.count) return NO;
                capabilities = agreed;
            } else if ([type isEqual:@"bonjour"]) return NO;
            if ([type isEqual:@"pc.etat"] && ![capabilities containsObject:@"etat"]) return NO;
            if ([type isEqual:@"ecran.modes"] && ![capabilities containsObject:@"ecran_modes"]) return NO;
            seen = BureauCanalNow();
            [_lock lock];
            _lastSeen = seen;
            if ([type isEqual:@"pc.etat"]) _state = message;
            [_lock broadcast];
            [_lock unlock];
            if (![type isEqual:@"pong"]) [self deliver:message];
            partialSince = buffer.length ? seen : 0;
        }
        if (buffer.length >= BureauCanalLimit) return NO;
      }
    }
    return YES;
}
- (void)run {
    NSTimeInterval backoff = 1;
    while (![self isStopped]) {
        @autoreleasepool {
            for (NSString *addressPort in _definition[@"addresses"]) {
                if ([self isStopped]) break;
                unsigned short base = [AccioAdresse port:addressPort];
                if (base < 4) continue;
                int fd = BureauConnect([AccioAdresse hote:addressPort], base - 3, 3);
                if (fd < 0) continue;
                if (fd >= FD_SETSIZE) { close(fd); continue; }
                [_lock lock];
                if (_stopped) { [_lock unlock]; close(fd); break; }
                _fd = fd;
                [_lock unlock];
                __attribute__((objc_precise_lifetime)) NSData *pin = _definition[@"cert"];
                NSData *cert = [AccioIdentite certificat], *keyData = [AccioIdentite cle];
                BIO *certBio = BIO_new_mem_buf(cert.bytes, (int)cert.length);
                BIO *keyBio = BIO_new_mem_buf(keyData.bytes, (int)keyData.length);
                X509 *client = certBio ? PEM_read_bio_X509(certBio, NULL, NULL, NULL) : NULL;
                EVP_PKEY *key = keyBio ? PEM_read_bio_PrivateKey(keyBio, NULL, NULL, NULL) : NULL;
                SSL_CTX *ctx = SSL_CTX_new(TLS_client_method());
                SSL *tls = NULL;
                if (ctx && client && key && pin.length && BureauTLSHybrid(ctx) &&
                    SSL_CTX_use_certificate(ctx, client) && SSL_CTX_use_PrivateKey(ctx, key) && SSL_CTX_check_private_key(ctx)) {
                    SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);
                    SSL_CTX_set_cert_verify_callback(ctx, BureauVerifyPeer, (__bridge void *)pin);
                    tls = SSL_new(ctx);
                }
                NSTimeInterval start = BureauCanalNow();
                if (tls && BureauSelectIdentity(tls, BureauCertificateHash(pin)) && SSL_set_fd(tls, fd) &&
                    BureauSecureConnect(tls, pin)) {
                    [_lock lock]; _connectedAddress = addressPort; [_lock unlock];
                    [self exchange:tls socket:fd];
                }
                SSL_free(tls); SSL_CTX_free(ctx); X509_free(client); EVP_PKEY_free(key);
                BIO_free(certBio); BIO_free(keyBio);
                [_lock lock];
                _fd = -1; _lastSeen = 0; _connectedAddress = nil; _state = nil;
                [_responses removeAllObjects];
                [_lock broadcast];
                close(fd);
                [_lock unlock];
                if (BureauCanalNow() - start > 12) backoff = 1;
            }
        }
        [_lock lock];
        NSDate *until = [NSDate dateWithTimeIntervalSinceNow:backoff];
        while (!_stopped && until.timeIntervalSinceNow > 0) [_lock waitUntilDate:until];
        [_lock unlock];
        backoff = MIN(30, backoff * 2);
    }
}
@end

@implementation BureauCanal {
    NSMutableDictionary<NSString *, BureauCanalWorker *> *_workers;
    NSInteger _nextID;
}
+ (instancetype)shared {
    static BureauCanal *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[self alloc] init]; shared->_workers = [NSMutableDictionary dictionary]; });
    return shared;
}
- (void)watch:(NSDictionary<NSString *, NSDictionary *> *)pcs {
    @synchronized (self) {
        for (NSString *key in [_workers.allKeys copy]) {
            if (![_workers[key].definition isEqual:pcs[key]]) { [_workers[key] stop]; [_workers removeObjectForKey:key]; }
        }
        for (NSString *key in pcs) {
            if (_workers[key]) continue;
            NSDictionary *definition = pcs[key];
            if (![definition[@"cert"] isKindOfClass:NSData.class] || ![definition[@"cert"] length] ||
                ![definition[@"addresses"] isKindOfClass:NSArray.class]) continue;
            BOOL valid = YES;
            for (id address in definition[@"addresses"]) if (![address isKindOfClass:NSString.class]) valid = NO;
            if (!valid) continue;
            BureauCanalWorker *worker = [[BureauCanalWorker alloc] initWithDefinition:definition];
            if (!worker) continue;
            __weak BureauCanalWorker *weakWorker = worker;
            worker.receive = ^(NSDictionary *message) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    @synchronized (self) {
                        BureauCanalWorker *current = weakWorker;
                        if (!current || self->_workers[key] != current) return;
                    }
                    if (self.onMessage) self.onMessage(key, message);
                });
            };
            _workers[key] = worker;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [worker run]; });
        }
    }
}
- (void)stopAll { [self watch:@{}]; }
- (BOOL)isLive:(NSString *)key { @synchronized (self) { return [_workers[key] isLive]; } }
- (NSString *)activeAddress:(NSString *)key { @synchronized (self) { return [_workers[key] activeAddress]; } }
- (NSDictionary *)waitForState:(NSString *)key certificate:(NSData *)certificate timeout:(NSTimeInterval)timeout {
    if (!key.length || !certificate.length) return nil;
    BureauCanalWorker *worker;
    @synchronized (self) {
        worker = _workers[key];
        if (![worker.definition[@"cert"] isEqual:certificate]) return nil;
    }
    NSDictionary *state = [worker waitForState:timeout];
    @synchronized (self) {
        return _workers[key] == worker ? state : nil;
    }
}
- (NSDictionary *)request:(NSDictionary *)message to:(NSString *)key certificate:(NSData *)certificate timeout:(NSTimeInterval)timeout {
    if (!key.length || !certificate.length) return nil;
    BureauCanalWorker *worker;
    NSMutableDictionary *numbered = [message mutableCopy];
    @synchronized (self) {
        worker = _workers[key];
        if (![worker.definition[@"cert"] isEqual:certificate]) return nil;
        numbered[@"id"] = @(++_nextID);
    }
    NSDictionary *response = [worker request:numbered timeout:timeout];
    @synchronized (self) { return _workers[key] == worker ? response : nil; }
}
- (NSInteger)send:(NSDictionary *)message to:(NSString *)key {
    @synchronized (self) {
        NSMutableDictionary *numbered = [message mutableCopy];
        numbered[@"id"] = @(++_nextID);
        return [_workers[key] enqueue:numbered] ? _nextID : 0;
    }
}
@end
