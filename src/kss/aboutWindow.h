// La fenêtre « About » : l'icône, la version et les crédits (credits.rtf).
// Entièrement dessinée en code, il n'y a plus de fichier .xib.

#import <Cocoa/Cocoa.h>

@class aboutHeader;

@interface aboutWindow : NSWindowController
{
    aboutHeader *header;
}

// nibName est ignoré : il reste pour que mainMenu.m n'ait pas à changer
- (instancetype)initWithWindowNibName:(NSString *)nibName;

@end
