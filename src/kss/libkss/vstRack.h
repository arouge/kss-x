// Le rack d'effets, entre la table de mixage et le volume général : l'égaliseur, la réverbération, et les plugins
// des autres, Audio Units ou VST3, dans l'ordre qu'on veut. La fenêtre : une ligne par effet, qu'on tire pour la déplacer.
// La lecture, l'export et le glisser vers le Finder suivent le même ordre. Les voix séparées se passent des plugins.

#import <Cocoa/Cocoa.h>
#import "libKss.h"
#import "effectChain.h"

@class vstRackView;

@interface vstRack : NSWindowController <NSWindowDelegate>
{
    vstRackView    *view;
    NSMutableArray *slots;
    NSTimer        *timer;
    NSInteger       picked;
}

// À appeler une fois, juste après [myKSS createAudio]
+ (void)installWithEngine:(kssObject *)engine;
+ (void)reopen:(NSArray *)names;

// Dans le rack, et pas contourné. Pour l'égaliseur, le BYPASS de la fenêtre Effects ne compte pas ici.
+ (BOOL)works:(ChainKind)kind;

// Pour un export : ce qu'on entend maintenant, à demander sur le fil principal.
+ (NSArray *)snapshot;

// Une chaîne à part, avec ces réglages. De n'importe quel fil ; à rendre avec giveBack:. NULL : un effet n'a pas démarré.
// L'égaliseur et la réverbération attendent encore leurs valeurs.
+ (CHAIN *)chainForSnapshot:(NSArray *)snapshot rate:(double)rate;
+ (AudioUnit)unitOf:(ChainKind)kind in:(CHAIN *)chain; // NULL : pas dans cette chaîne
+ (void)giveBack:(CHAIN *)chain;

@end

// Envoyée quand un effet arrive, part ou est contourné
extern NSString * const rackChanged;

// Le fil audio passe ici à la sortie du mixeur, juste avant le spectre (soundSpectrum.m)
extern void vstRackSound(AudioUnitRenderActionFlags *flags, UInt32 frames, AudioBufferList *data);
