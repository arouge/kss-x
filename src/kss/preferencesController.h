// La fenêtre « Preferences ». Entièrement dessinée en code, il n'y a plus de fichier .xib.

#import <Cocoa/Cocoa.h>

@class preferencesView;

@interface preferencesController : NSWindowController
{
    preferencesView *view;
}

@property (nonatomic, weak) id coordinator;

// nibName est ignoré : il reste pour que mainMenu.m n'ait pas à changer
- (instancetype)initWithWindowNibName:(NSString *)nibName coordinator:(id)coordinator;

@end
