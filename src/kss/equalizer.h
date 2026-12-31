//
//  equalizer.h
//  KSS-X
//
//  Created by Valken on 19.03.2026.
//  La fenêtre « Effects » : égaliseur paramétrique, réverbération et volume.
//  Entièrement dessinée en code, il n'y a plus de fichier .xib.
//

#import <Cocoa/Cocoa.h>
#import "parametricEQ.h"

@class equalizerView;

@interface equalizer : NSWindowController <NSWindowDelegate>
{
    equalizerView *view;
    NSTimer *spectrumTimer;
}

@property (nonatomic, weak) id coordinator;

// nibName est ignoré : il reste pour que mainMenu.m n'ait pas à changer.
// Les réglages enregistrés sont appliqués au moteur dès la création.
- (instancetype)initWithWindowNibName:(NSString *)nibName coordinator:(id)coordinator;

// Appelées par la vue quand un réglage change
- (void)applyPoints:(const EqPoint *)points count:(int)count;
- (void)applyReverb:(float)value;
- (void)applyVolume:(float)value;
- (void)applyBypass:(BOOL)bypass;

- (void)toggleBypass; // du rack d'effets

@end
