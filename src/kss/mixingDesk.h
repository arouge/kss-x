
// Table de mixage : PSG et SCC, OPLL, OPL, MoonSound.
// La fenêtre est entièrement dessinée en code : pas de fichier .xib.

#import <Cocoa/Cocoa.h>
#import "libKss.h"

@class mixingDeskView;

@interface mixingDesk : NSWindowController <NSWindowDelegate>
{
    mixingDeskView *deskView;
    NSTimer *refreshTimer;
}

// À appeler une fois, juste après [myKSS createAudio].
// Ajoute « Mixing Desk » au menu Fenêtre (raccourci : ctrl-cmd-M).
+ (void)installWithEngine:(kssObject *)engine;

- (void)selectPage:(int)page; // 0 : PSG et SCC, 1 : OPLL, 2 : OPL, 3 : MoonSound FM, 4 : MoonSound ondes

// Pour le lecteur (kssPlayer.m)
+ (void)toggleDesk;                                          // ouvre ou ferme la table
+ (BOOL)deskIsOpen;
+ (void)reopen:(NSArray *)names;                              // au lancement : les fenêtres de la dernière fois
+ (BOOL)mixWave:(signed char *)points count:(int)count;      // l'onde de tout ce qu'on entend ; NO en pause

@end
