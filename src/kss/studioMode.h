// Mode studio : un fond gris foncé sur tous les écrans, et les fenêtres de KSS-X rangées dessus.

#import <Cocoa/Cocoa.h>

@interface studioMode : NSObject
{
    NSMutableArray *covers;     // un fond par écran
    NSMutableArray *places;     // fenêtres déjà rangées, avec leur position d'avant
    NSMenuItem     *menuItem;
    id   escapeMonitor;
    BOOL active;
}

// À appeler une fois au lancement. Ajoute « Studio Mode » au menu Fenêtre (raccourci : maj-cmd-F).
+ (void)install;
+ (void)toggle;     // entre ou sort ; Échap sort aussi

@end
