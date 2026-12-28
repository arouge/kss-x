//
//  equalizer.h
//  KSS-X
//
//  Created by Valken on 19.03.2026.
//  La fenêtre « Effects » : égaliseur, réverbération et volume.
//  Entièrement dessinée en code, il n'y a plus de fichier .xib.
//

#import <Cocoa/Cocoa.h>

@class equalizerView;

@interface equalizer : NSWindowController
{
    equalizerView *view;
}

@property (nonatomic, weak) id coordinator;

// nibName est ignoré : il reste pour que mainMenu.m n'ait pas à changer.
// Les réglages enregistrés sont appliqués au moteur dès la création.
- (instancetype)initWithWindowNibName:(NSString *)nibName coordinator:(id)coordinator;

// Appelées par la vue quand un réglage change
- (void)applyFader:(int)fader value:(float)value;
- (void)applyBypass:(BOOL)bypass;

@end
