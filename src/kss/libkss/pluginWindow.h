// La fenêtre d'un plugin du rack : une Audio Unit ou un VST3. Elle prend la taille que le plugin demande.

#import <Cocoa/Cocoa.h>
#import <AudioUnit/AudioUnit.h>
#include "vsthost.h"

@interface pluginWindow : NSWindowController <NSWindowDelegate>
{
    VSTHOST   *vst;          // l'un ou l'autre ; non possédés
    AudioUnit  unit;
    NSView    *stage;        // la vue du plugin y est posée
    NSView    *unitView;
    id         controller;   // celui d'une Audio Unit récente
    NSString  *note;         // à la place du plugin, s'il n'a rien à montrer
    NSSize     plugin;       // sa taille ; 0 : rien
    BOOL       sizing;
}

// key : sous quel nom macOS retient sa place
- (id)initWithVst:(VSTHOST *)host unit:(AudioUnit)audioUnit title:(NSString *)title key:(NSString *)key;

// À appeler avant de supprimer le plugin
- (void)shut;

@end
