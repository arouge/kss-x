// Imprimer une partition : une fenêtre demande le titre, le sous-titre et le nom des voix, puis macOS prend le relais.
// Les pages elles-mêmes sont dans scoreView.h (scorePages).

#import <Cocoa/Cocoa.h>
#import "scoreSheet.h"

@interface scorePrint : NSObject

// key : ce qui désigne le morceau. Ses noms sont retrouvés la prochaine fois
+ (void)printSheet:(const SHEET *)sheet title:(NSString *)title key:(NSString *)key;

@end
