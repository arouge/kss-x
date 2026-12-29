// Les textes de KSS-X. Ils sont tous dans Localizable.xcstrings, qu'on ouvre dans Xcode comme un tableau :
// une ligne par texte, une colonne par langue. KSS-X suit la langue du Mac, ou celle choisie pour lui dans
// Réglages Système > Général > Langue et région > Applications.
//
// Pour un nouveau texte : L(@"Le texte anglais") ici, et une ligne dans le catalogue avec ce texte pour clé.
// Un texte absent du catalogue s'affiche en anglais.
//
// Trois règles, à cause du japonais et du coréen surtout :
// - jamais de phrase assemblée par morceaux : une phrase entière par texte, l'ordre des mots change ;
// - deux valeurs peuvent s'échanger : %2$@ avant %1$@ ;
// - un texte pour le singulier, un pour le pluriel : LN() choisit.

#import <Cocoa/Cocoa.h>

// Ce qui suit « | » n'est qu'une précision pour le traducteur : L(@"off|volume") affiche « off »
extern NSString *L(NSString *english) NS_FORMAT_ARGUMENT(1);
extern NSString *LN(NSString *one, NSString *many, NSInteger count) NS_FORMAT_ARGUMENT(1);

// Le titre d'un morceau, à l'écran. Dans la liste elle-même, il reste tel quel.
extern NSString *shownTitle(NSString *title);

// « en », « fr », « it », « es », « pt », « ja » ou « ko »
extern NSString *shownLanguage(void);

// Les menus de MainMenu.xib. Ceux que macOS ajoute lui-même sont déjà traduits.
extern void translateMenus(void);
