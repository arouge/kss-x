/* kssPlayer : la fenêtre du lecteur. Tout est dessiné en code, il n'y a plus de fichier .xib. */

#import <Cocoa/Cocoa.h>
#import "mainMenu.h"
#import "libKss.h"
#import "m3uParser.h"
#import "AUDIOToolbox.h"

@class kssPlayerDisplay, kssPlayerWave, kssPlayerButton, kssPlayerTable;

@interface kssPlayer : NSWindowController
{
    // Affichage
    kssPlayerDisplay *display;
    kssPlayerWave    *wave;
    kssPlayerTable   *table;
    kssPlayerButton  *playButton;
    kssPlayerButton  *mixerButton;
    NSSearchField    *searchField;
    NSTimer          *waveTimer;
    
    // Lecture
    NSMutableArray *m3uArray;
    NSArray        *shownTracks;    // les morceaux affichés : toute la liste, ou ceux que la recherche a trouvés
    NSString       *searched;       // la recherche en cours
    NSInteger selectedPlayListItem; // le morceau en cours, -1 : aucun
    int  secondPlayed;
    int  trackDuration;
    int  trackFade; // fondu de fin, après la durée
    int  paused;
    BOOL m_randomize;
    BOOL m_respectTime;             // ignorer la durée de la liste
}

@property (nonatomic, weak) id coordinator;
@property (nonatomic, strong) id eventMonitor;

// nibName est ignoré : il reste pour que mainMenu.m n'ait pas à changer
- (instancetype)initWithWindowNibName:(NSString *)nibName coordinator:(id)coordinator;

- (IBAction)openFile;
- (void)openRecent:(NSString *)filename;
- (void)openFiles:(NSArray *)paths; // du Finder, du Dock ou lâchés sur la fenêtre : on en joue un
- (NSMutableArray *)openKss:(NSString *)fileLocation;

- (IBAction)togglePause:(id)sender;
- (IBAction)next:(id)sender;
- (IBAction)previous:(id)sender;
- (IBAction)onDoubleClick:(id)sender;   // joue la ligne sélectionnée
- (IBAction)randomize:(id)sender;
- (IBAction)respectTime:(id)sender;

- (void)timeUpdated;                    // appelé chaque seconde par le moteur
- (void)resetTime;
- (void)songMoved:(int)seconds;         // le morceau est arrivé où la barre l'a envoyé
- (int)aleatoire:(int)max;

@end
