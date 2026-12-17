// Phrase de secours : grille des 12 mots et saisie sur un nouveau téléphone (AccioSecours.h).

#import "AccioSecours.h"
#import "AccioProprietaire.h"
#import "../Utility/BureauPalette.h"

static const NSUInteger AccioSecoursMots = 12;
static const NSUInteger AccioSecoursColonnes = 3;

static UILabel *AccioSecoursTexte(NSString *texte, UIFont *police, UIColor *couleur) {
    UILabel *label = [[UILabel alloc] init];
    label.text = texte;
    label.font = police;
    label.textColor = couleur;
    label.numberOfLines = 0;
    label.adjustsFontForContentSizeCategory = YES;
    return label;
}

static UIFont *AccioSecoursPolice(UIFontTextStyle style, UIFontWeight graisse) {
    UIFontDescriptor *base = [UIFontDescriptor preferredFontDescriptorWithTextStyle:style];
    UIFont *police = [UIFont systemFontOfSize:base.pointSize weight:graisse];
    return [[UIFontMetrics metricsForTextStyle:style] scaledFontForFont:police];
}

// Mot sans accents ni majuscules, comme la bibliothèque le compare
static NSString *AccioSecoursPlie(NSString *texte) {
    NSString *net = [texte stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return [net stringByFoldingWithOptions:NSDiacriticInsensitiveSearch | NSCaseInsensitiveSearch locale:nil];
}

// Le mot de la liste que désigne la saisie : 4 lettres au moins, un seul mot possible
static NSString *AccioSecoursMot(NSString *texte) {
    NSString *plie = AccioSecoursPlie(texte);
    if (plie.length < 4) return nil;
    NSArray<NSString *> *possibles = [AccioProprietaire suggestions:plie nombre:2];
    return possibles.count == 1 ? possibles.firstObject : nil;
}

static UIView *AccioSecoursCase(NSUInteger numero, NSString *mot) {
    UIView *fond = [[UIView alloc] init];
    fond.backgroundColor = UIColor.tertiarySystemFillColor;
    fond.layer.cornerRadius = 12;
    fond.layer.cornerCurve = kCACornerCurveContinuous;
    UILabel *rang = AccioSecoursTexte([NSString stringWithFormat:@"%lu", (unsigned long)numero],
                                      [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1], UIColor.secondaryLabelColor);
    rang.textAlignment = NSTextAlignmentRight;
    [rang setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [rang setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UILabel *texte = AccioSecoursTexte(mot, AccioSecoursPolice(UIFontTextStyleBody, UIFontWeightSemibold), UIColor.labelColor);
    texte.numberOfLines = 1;
    texte.adjustsFontSizeToFitWidth = YES;
    texte.minimumScaleFactor = 0.6;
    UIStackView *ligne = [[UIStackView alloc] initWithArrangedSubviews:@[rang, texte]];
    ligne.axis = UILayoutConstraintAxisHorizontal;
    ligne.alignment = UIStackViewAlignmentFirstBaseline;
    ligne.spacing = 6;
    ligne.translatesAutoresizingMaskIntoConstraints = NO;
    [fond addSubview:ligne];
    [NSLayoutConstraint activateConstraints:@[
        [rang.widthAnchor constraintGreaterThanOrEqualToConstant:16],
        [ligne.leadingAnchor constraintEqualToAnchor:fond.leadingAnchor constant:10],
        [ligne.trailingAnchor constraintEqualToAnchor:fond.trailingAnchor constant:-8],
        [ligne.topAnchor constraintEqualToAnchor:fond.topAnchor constant:12],
        [ligne.bottomAnchor constraintEqualToAnchor:fond.bottomAnchor constant:-12],
    ]];
    fond.isAccessibilityElement = YES;
    fond.accessibilityLabel = [NSString stringWithFormat:@"Mot %lu : %@", (unsigned long)numero, mot];
    return fond;
}

static UIStackView *AccioSecoursLignes(NSArray<UIView *> *cases) {
    UIStackView *grille = [[UIStackView alloc] init];
    grille.axis = UILayoutConstraintAxisVertical;
    grille.spacing = 8;
    for (NSUInteger debut = 0; debut < cases.count; debut += AccioSecoursColonnes) {
        NSRange rang = NSMakeRange(debut, MIN(AccioSecoursColonnes, cases.count - debut));
        UIStackView *ligne = [[UIStackView alloc] initWithArrangedSubviews:[cases subarrayWithRange:rang]];
        ligne.axis = UILayoutConstraintAxisHorizontal;
        ligne.distribution = UIStackViewDistributionFillEqually;
        ligne.alignment = UIStackViewAlignmentFill;
        ligne.spacing = 8;
        [grille addArrangedSubview:ligne];
    }
    return grille;
}

UIView *AccioSecoursGrille(NSArray<NSString *> *mots) {
    NSMutableArray<UIView *> *cases = [NSMutableArray array];
    for (NSUInteger i = 0; i < mots.count; i++) [cases addObject:AccioSecoursCase(i + 1, mots[i])];
    return AccioSecoursLignes(cases);
}

static UIButton *AccioSecoursBouton(NSString *titre, BOOL principal) {
    UIButtonConfiguration *config = principal ? [UIButtonConfiguration filledButtonConfiguration]
                                              : [UIButtonConfiguration plainButtonConfiguration];
    config.title = titre;
    config.buttonSize = UIButtonConfigurationSizeLarge;
    config.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    if (principal) {
        config.baseBackgroundColor = BureauAccent();
        config.baseForegroundColor = BureauOnAccent();
        config.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attributs) {
            NSMutableDictionary *gras = [attributs mutableCopy];
            gras[NSFontAttributeName] = AccioSecoursPolice(UIFontTextStyleHeadline, UIFontWeightSemibold);
            return gras;
        };
    } else {
        config.baseForegroundColor = BureauAccent();
    }
    UIButton *bouton = [UIButton buttonWithConfiguration:config primaryAction:nil];
    bouton.titleLabel.adjustsFontForContentSizeCategory = YES;
    return bouton;
}

@interface AccioSecoursSaisie () <UITextFieldDelegate>
@end

@implementation AccioSecoursSaisie {
    NSMutableArray<UITextField *> *_champs;
    NSMutableArray<UIView *> *_cases;
    UIStackView *_suggestions;
    UILabel *_erreur;
    UIButton *_valider;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                                                                                          target:self action:@selector(fermer)];
    UIScrollView *defilement = [[UIScrollView alloc] init];
    defilement.translatesAutoresizingMaskIntoConstraints = NO;
    defilement.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    defilement.alwaysBounceVertical = YES;
    [self.view addSubview:defilement];

    UIStackView *contenu = [[UIStackView alloc] init];
    contenu.axis = UILayoutConstraintAxisVertical;
    contenu.spacing = 16;
    contenu.translatesAutoresizingMaskIntoConstraints = NO;
    [defilement addSubview:contenu];

    UILabel *titre = AccioSecoursTexte(@"Retrouver mes PC", AccioSecoursPolice(UIFontTextStyleLargeTitle, UIFontWeightBold),
                                       UIColor.labelColor);
    titre.accessibilityTraits = UIAccessibilityTraitHeader;
    [contenu addArrangedSubview:titre];
    [contenu setCustomSpacing:8 afterView:titre];
    [contenu addArrangedSubview:AccioSecoursTexte(@"Saisissez votre phrase de secours. Quatre lettres suffisent par mot.",
                                                  [UIFont preferredFontForTextStyle:UIFontTextStyleCallout],
                                                  UIColor.secondaryLabelColor)];

    _champs = [NSMutableArray array];
    _cases = [NSMutableArray array];
    for (NSUInteger i = 0; i < AccioSecoursMots; i++) [_cases addObject:[self caseDeSaisie:i]];
    [contenu addArrangedSubview:AccioSecoursLignes(_cases)];

    _suggestions = [[UIStackView alloc] init];
    _suggestions.axis = UILayoutConstraintAxisHorizontal;
    _suggestions.spacing = 8;
    _suggestions.alignment = UIStackViewAlignmentCenter;
    UIView *rangee = [[UIView alloc] init];
    _suggestions.translatesAutoresizingMaskIntoConstraints = NO;
    [rangee addSubview:_suggestions];
    [NSLayoutConstraint activateConstraints:@[
        [_suggestions.leadingAnchor constraintEqualToAnchor:rangee.leadingAnchor],
        [_suggestions.trailingAnchor constraintLessThanOrEqualToAnchor:rangee.trailingAnchor],
        [_suggestions.topAnchor constraintEqualToAnchor:rangee.topAnchor],
        [_suggestions.bottomAnchor constraintEqualToAnchor:rangee.bottomAnchor],
        [rangee.heightAnchor constraintGreaterThanOrEqualToConstant:40],
    ]];
    [contenu addArrangedSubview:rangee];

    UIView *note = [[UIView alloc] init];
    note.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    note.layer.cornerRadius = 14;
    note.layer.cornerCurve = kCACornerCurveContinuous;
    UILabel *noteTexte = AccioSecoursTexte(@"Vos PC doivent être allumés et sur le même réseau Wi-Fi que ce téléphone.",
                                           [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline],
                                           UIColor.secondaryLabelColor);
    noteTexte.translatesAutoresizingMaskIntoConstraints = NO;
    [note addSubview:noteTexte];
    [NSLayoutConstraint activateConstraints:@[
        [noteTexte.leadingAnchor constraintEqualToAnchor:note.leadingAnchor constant:14],
        [noteTexte.trailingAnchor constraintEqualToAnchor:note.trailingAnchor constant:-14],
        [noteTexte.topAnchor constraintEqualToAnchor:note.topAnchor constant:14],
        [noteTexte.bottomAnchor constraintEqualToAnchor:note.bottomAnchor constant:-14],
    ]];
    [contenu addArrangedSubview:note];

    _erreur = AccioSecoursTexte(nil, [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline], BureauFailFlame());
    _erreur.hidden = YES;
    [contenu addArrangedSubview:_erreur];

    __weak typeof(self) faible = self;
    _valider = AccioSecoursBouton(@"Retrouver mes PC", YES);
    [_valider addAction:[UIAction actionWithHandler:^(UIAction *action) { [faible valider]; }]
       forControlEvents:UIControlEventPrimaryActionTriggered];
    _valider.enabled = NO;
    [contenu addArrangedSubview:_valider];
    [contenu setCustomSpacing:4 afterView:_valider];
    UIButton *scanner = AccioSecoursBouton(@"Pas de phrase ? Scanner le code du PC", NO);
    [scanner addAction:[UIAction actionWithHandler:^(UIAction *action) {
        AccioSecoursSaisie *moi = faible;
        void (^ensuite)(void) = moi.onScanner;
        [moi.presentingViewController dismissViewControllerAnimated:YES completion:ensuite];
    }] forControlEvents:UIControlEventPrimaryActionTriggered];
    [contenu addArrangedSubview:scanner];

    UILayoutGuide *sur = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [defilement.topAnchor constraintEqualToAnchor:sur.topAnchor],
        [defilement.leadingAnchor constraintEqualToAnchor:sur.leadingAnchor],
        [defilement.trailingAnchor constraintEqualToAnchor:sur.trailingAnchor],
        [defilement.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor],
        [contenu.topAnchor constraintEqualToAnchor:defilement.contentLayoutGuide.topAnchor constant:12],
        [contenu.bottomAnchor constraintEqualToAnchor:defilement.contentLayoutGuide.bottomAnchor constant:-24],
        [contenu.leadingAnchor constraintEqualToAnchor:defilement.contentLayoutGuide.leadingAnchor constant:20],
        [contenu.trailingAnchor constraintEqualToAnchor:defilement.contentLayoutGuide.trailingAnchor constant:-20],
        [contenu.widthAnchor constraintEqualToAnchor:defilement.frameLayoutGuide.widthAnchor constant:-40],
    ]];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    NSUInteger ouvert = [_champs indexOfObjectPassingTest:^BOOL(UITextField *champ, NSUInteger i, BOOL *stop) {
        return champ.isFirstResponder;
    }];
    if (ouvert == NSNotFound) [_champs.firstObject becomeFirstResponder];
}

- (UIView *)caseDeSaisie:(NSUInteger)indice {
    UIView *fond = [[UIView alloc] init];
    fond.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    fond.layer.cornerRadius = 12;
    fond.layer.cornerCurve = kCACornerCurveContinuous;
    fond.layer.borderWidth = BureauHairline(fond);
    fond.layer.borderColor = [UIColor.separatorColor resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    UILabel *rang = AccioSecoursTexte([NSString stringWithFormat:@"%lu", (unsigned long)indice + 1],
                                      [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1], UIColor.secondaryLabelColor);
    rang.textAlignment = NSTextAlignmentRight;
    rang.isAccessibilityElement = NO;
    [rang setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UITextField *champ = [[UITextField alloc] init];
    champ.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    champ.adjustsFontForContentSizeCategory = YES;
    champ.adjustsFontSizeToFitWidth = YES;
    champ.minimumFontSize = 11;
    // Les mots ne passent ni par la correction, ni par les suggestions du clavier
    champ.autocapitalizationType = UITextAutocapitalizationTypeNone;
    champ.autocorrectionType = UITextAutocorrectionTypeNo;
    champ.spellCheckingType = UITextSpellCheckingTypeNo;
    champ.smartQuotesType = UITextSmartQuotesTypeNo;
    champ.smartDashesType = UITextSmartDashesTypeNo;
    champ.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
    champ.inlinePredictionType = UITextInlinePredictionTypeNo;
    champ.returnKeyType = indice + 1 == AccioSecoursMots ? UIReturnKeyGo : UIReturnKeyNext;
    champ.accessibilityLabel = [NSString stringWithFormat:@"Mot %lu", (unsigned long)indice + 1];
    champ.delegate = self;
    champ.tag = (NSInteger)indice;
    [champ addTarget:self action:@selector(change:) forControlEvents:UIControlEventEditingChanged];
    [champ addTarget:self action:@selector(actif:) forControlEvents:UIControlEventEditingDidBegin];
    [_champs addObject:champ];
    UIStackView *ligne = [[UIStackView alloc] initWithArrangedSubviews:@[rang, champ]];
    ligne.axis = UILayoutConstraintAxisHorizontal;
    ligne.alignment = UIStackViewAlignmentCenter;
    ligne.spacing = 6;
    ligne.translatesAutoresizingMaskIntoConstraints = NO;
    [fond addSubview:ligne];
    [NSLayoutConstraint activateConstraints:@[
        [rang.widthAnchor constraintGreaterThanOrEqualToConstant:16],
        [ligne.leadingAnchor constraintEqualToAnchor:fond.leadingAnchor constant:8],
        [ligne.trailingAnchor constraintEqualToAnchor:fond.trailingAnchor constant:-8],
        [ligne.topAnchor constraintEqualToAnchor:fond.topAnchor],
        [ligne.bottomAnchor constraintEqualToAnchor:fond.bottomAnchor],
        [fond.heightAnchor constraintGreaterThanOrEqualToConstant:46],
        [champ.heightAnchor constraintGreaterThanOrEqualToConstant:44],
    ]];
    // Un toucher n'importe où dans la case ouvre le champ
    UITapGestureRecognizer *toucher = [[UITapGestureRecognizer alloc] initWithTarget:champ action:@selector(becomeFirstResponder)];
    [fond addGestureRecognizer:toucher];
    return fond;
}

- (void)fermer {
    [self.presentingViewController dismissViewControllerAnimated:YES completion:nil];
}

// Vert : le mot est trouvé ; rouge : aucun mot ne commence ainsi
- (void)marquer:(UITextField *)champ {
    UIView *fond = _cases[(NSUInteger)champ.tag];
    NSString *plie = AccioSecoursPlie(champ.text);
    BOOL trouve = AccioSecoursMot(champ.text) != nil;
    BOOL faux = plie.length > 0 && [AccioProprietaire suggestions:plie nombre:1].count == 0;
    fond.layer.borderWidth = trouve || faux ? 2 : BureauHairline(fond);
    UIColor *couleur = trouve ? BureauAccent() : (faux ? BureauFailFlame() : UIColor.separatorColor);
    fond.layer.borderColor = [couleur resolvedColorWithTraitCollection:self.traitCollection].CGColor;
}

- (void)traitCollectionDidChange:(UITraitCollection *)precedent {
    [super traitCollectionDidChange:precedent];
    for (UITextField *champ in _champs) [self marquer:champ];
}

- (void)actif:(UITextField *)champ {
    [self proposer:champ];
}

- (void)change:(UITextField *)champ {
    // Une phrase collée d'un bloc se répartit dans les cases suivantes
    NSArray<NSString *> *morceaux = [champ.text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    morceaux = [morceaux filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    if (morceaux.count > 1) {
        NSUInteger i = (NSUInteger)champ.tag;
        for (NSString *mot in morceaux) {
            if (i >= AccioSecoursMots) break;
            _champs[i].text = mot;
            [self marquer:_champs[i]];
            i++;
        }
        [_champs[MIN(i, AccioSecoursMots) - 1] becomeFirstResponder];
    }
    [self marquer:champ];
    _erreur.hidden = YES;
    [self proposer:champ];
    [self majValider];
}

- (void)majValider {
    NSUInteger remplis = 0;
    for (UITextField *champ in _champs) remplis += AccioSecoursPlie(champ.text).length > 0;
    _valider.enabled = remplis == AccioSecoursMots;
}

// Au plus 3 mots de la liste qui commencent comme la saisie de ce champ
- (void)proposer:(UITextField *)champ {
    for (UIView *vue in _suggestions.arrangedSubviews) [vue removeFromSuperview];
    NSString *plie = AccioSecoursPlie(champ.text);
    if (plie.length == 0) return;
    NSArray<NSString *> *mots = [AccioProprietaire suggestions:plie nombre:3];
    if (mots.count == 1 && [AccioSecoursPlie(mots.firstObject) isEqual:plie]) return;
    __weak typeof(self) faible = self;
    for (NSString *mot in mots) {
        UIButtonConfiguration *config = mots.count == 1 ? [UIButtonConfiguration filledButtonConfiguration]
                                                        : [UIButtonConfiguration grayButtonConfiguration];
        config.title = mot;
        config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        if (mots.count == 1) {
            config.baseBackgroundColor = BureauAccent();
            config.baseForegroundColor = BureauOnAccent();
        }
        UIButton *bouton = [UIButton buttonWithConfiguration:config primaryAction:[UIAction actionWithHandler:^(UIAction *action) {
            champ.text = mot;
            [faible marquer:champ];
            [faible suivant:champ];
        }]];
        bouton.accessibilityHint = @"Remplit ce mot";
        [_suggestions addArrangedSubview:bouton];
    }
}

// Complète le mot s'il n'y en a qu'un, puis passe à la case suivante
- (void)suivant:(UITextField *)champ {
    NSString *mot = AccioSecoursMot(champ.text);
    if (mot) champ.text = mot;
    [self marquer:champ];
    [self majValider];
    NSUInteger i = (NSUInteger)champ.tag + 1;
    if (i < AccioSecoursMots) {
        [_champs[i] becomeFirstResponder];
    } else {
        [champ resignFirstResponder];
        [self proposer:champ];
    }
}

- (BOOL)textField:(UITextField *)champ shouldChangeCharactersInRange:(NSRange)plage replacementString:(NSString *)texte {
    // Une espace après un mot : mot suivant
    if ([texte isEqual:@" "] && AccioSecoursPlie(champ.text).length > 0) {
        [self suivant:champ];
        return NO;
    }
    return YES;
}

- (BOOL)textFieldShouldReturn:(UITextField *)champ {
    if ((NSUInteger)champ.tag + 1 == AccioSecoursMots && _valider.enabled) {
        [self suivant:champ];
        [self valider];
    } else {
        [self suivant:champ];
    }
    return NO;
}

- (void)valider {
    NSMutableArray<NSString *> *mots = [NSMutableArray array];
    NSUInteger inconnu = NSNotFound;
    for (UITextField *champ in _champs) {
        NSString *mot = AccioSecoursMot(champ.text);
        if (!mot && inconnu == NSNotFound) inconnu = (NSUInteger)champ.tag;
        [mots addObject:mot ?: AccioSecoursPlie(champ.text)];
    }
    NSData *entropie = inconnu == NSNotFound ? [AccioProprietaire entropieDePhrase:[mots componentsJoinedByString:@" "]] : nil;
    if (!entropie) {
        _erreur.text = inconnu != NSNotFound
            ? [NSString stringWithFormat:@"Le mot n° %lu n'est pas dans la liste. Vérifiez son orthographe.", (unsigned long)inconnu + 1]
            : @"Ces 12 mots ne forment pas une phrase de secours : un mot est mal recopié ou à la mauvaise place.";
        _erreur.hidden = NO;
        [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeError];
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, _erreur.text);
        if (inconnu != NSNotFound) [_champs[inconnu] becomeFirstResponder];
        return;
    }
    [self.view endEditing:YES];
    void (^ensuite)(NSData *) = self.onEntropie;
    [self.presentingViewController dismissViewControllerAnimated:YES completion:^{
        if (ensuite) ensuite(entropie);
    }];
}

@end
