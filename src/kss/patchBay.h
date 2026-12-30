// La baie de brassage : on tire un câble d'une piste à une autre, et ses notes sont jouées avec le son de l'autre.
// Un seul saut : une piste joue toujours ce que le morceau avait écrit pour celle d'où part le câble.
// La piste de départ perd son propre son, celle d'arrivée perd sa propre partie, sauf si elle est elle-même envoyée ailleurs.
// Un clic sur une piste montre le son qu'elle donne aux notes qu'elle reçoit : celui du morceau, ou un son à soi.
// Le travail se fait dans libkss/kssroute.c. La fenêtre est entièrement dessinée en code : pas de fichier .xib.

#import <Cocoa/Cocoa.h>
#import "libKss.h"

@class patchBayView;

@interface patchBay : NSWindowController <NSWindowDelegate>
{
    patchBayView *view;
    NSTimer *refreshTimer;
}

// À appeler une fois, après [mixingDesk installWithEngine:]. Remet les câbles de la dernière fois et ajoute la ligne au menu Fenêtre.
+ (void)installWithEngine:(kssObject *)engine;

// Au lancement : la rouvre si elle est dans la liste des fenêtres de la dernière fois
+ (void)reopen:(NSArray *)names;

// Les câbles et les sons en service, pour l'export et le glisser, sans les appareils MIDI. Aucun câble si la baie est contournée.
+ (void)readRoutes:(ROUTES *)routes;

// D'où vient ce que joue une piste : elle-même, une autre, ou -1 si elle se tait. Les numéros sont ceux de kssroute.h.
+ (int)sourceOfTrack:(int)track;

// Le bruit du PSG est parti par son câble : ses trois voies n'en font plus
+ (BOOL)takesNoise;

// Le nom de l'instrument que joue une voie FM ou d'ondes : celui de la baie si un câble y arrive, sinon celui du morceau
+ (NSString *)instrumentOfTrack:(int)track;
// Celui d'un sample de la ROM de la MoonSound
+ (NSString *)instrumentOfTone:(int)tone;

@end
