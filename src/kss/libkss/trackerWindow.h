// Le tracker : la partition d'un morceau telle qu'elle est codée dans son fichier, une colonne par voix.
// Elle s'affiche sans rien jouer (voir tracker.h). Si ce morceau est celui qu'on entend, la ligne en cours s'allume.
// SCORE montre la même chose sur des portées (voir scoreView.h).

#import <Cocoa/Cocoa.h>
#import "libKss.h"
#import "scoreSheet.h"

@class trackerHead, trackerNames, trackerTimes, trackerGrid, trackerSplit, scorePaper, scoreSide;

@interface trackerWindow : NSWindowController <NSWindowDelegate>
{
    trackerHead  *head;
    trackerNames *names;
    trackerTimes *times;
    trackerGrid  *grid;
    NSScrollView *scroll;       // le tracker
    scorePaper   *paper;
    scoreSide    *side;
    NSScrollView *sheetScroll;  // la partition
    NSTimer      *timer;
    trackerSplit *split;        // la barre entre les deux
    BOOL          withGrid, withSheet; // ce qu'on montre : l'un, l'autre, ou les deux côte à côte
    CGFloat       gridZoom, sheetZoom; // 1 : la taille normale
    BOOL          settling;     // c'est nous qui changeons la largeur, pas l'utilisateur
    
    NSDictionary *shown;        // le morceau affiché, une entrée de la liste du lecteur
    NSArray      *shownList;    // cette liste
    id            job;          // la recherche en cours
    SHEET_CHOICE  choice;       // ce qu'on a corrigé dans la partition de ce morceau
    int           row;          // la ligne qu'on entend, -1 : aucune
    BOOL          following;    // il montre le morceau qu'on entend : il passera au suivant avec lui
    BOOL          moving;       // c'est nous qui faisons défiler, pas la souris
    NSTimeInterval advanced;    // la dernière fois que la musique a avancé
    NSTimeInterval touched;     // la dernière fois qu'on a fait défiler à la main
    NSTimeInterval slidAt;      // et la partition
}

// À appeler une fois, juste après [myKSS createAudio]
+ (void)installWithEngine:(kssObject *)engine;

// Un VGM n'a pas de partition : c'est un enregistrement de ce que les puces ont reçu
+ (BOOL)canShow:(NSDictionary *)track;
+ (void)show:(NSDictionary *)track of:(NSArray *)list asScore:(BOOL)asScore;

// Un ou plusieurs morceaux en fichiers MIDI, une piste par voix (voir midiFile.h). Demande où les mettre
+ (void)exportMidi:(NSArray *)tracks of:(NSArray *)list;

// Un morceau commence : si le tracker montrait celui d'avant, il passe à celui-ci
+ (void)songStarted:(NSDictionary *)track of:(NSArray *)list;

@end
