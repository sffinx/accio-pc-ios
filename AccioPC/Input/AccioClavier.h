// Accio PC — traduction des touches de l'iPhone ou de l'iPad en touches virtuelles Windows.

#import <UIKit/UIKit.h>

// Une touche à envoyer, avec la touche de modification à tenir pendant ce temps (0 sinon).
typedef struct {
    unsigned short touche;
    unsigned short toucheModificateur;
    unsigned char modificateur;
} AccioTouche;

@interface AccioClavier : NSObject

// Clavier matériel. NO si la touche n'a pas d'équivalent.
+ (BOOL)envoyerPression:(UIPress *)pression enfoncee:(BOOL)enfoncee;

// Caractère tapé au clavier virtuel ; touche 0 si aucun équivalent direct.
+ (AccioTouche)toucheDuCaractere:(unichar)caractere modificateurs:(UIKeyModifierFlags)modificateurs;

@end
