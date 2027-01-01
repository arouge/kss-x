// La partition dessinée : une portée par voix, qui défile avec la musique. Les notes viennent de scoreSheet.h.

#import <Cocoa/Cocoa.h>
#import "scoreSheet.h"

// Clic droit sur une note : le délégué de la fenêtre reçoit startMeasure:, et picked dit où
// La musique, dans la vue qui défile
@interface scorePaper : NSView
{
    @public
    const SHEET *sheet;     // non retenu : appartient à la recherche du tracker
    double  now;            // la position jouée, -1 : aucune
    int     frame;          // l'image jouée
    CGFloat perUnit;        // largeur d'une unité
    CGFloat tops[80];       // la ligne du haut de chaque portée
    CGFloat tall;
    int     tempoCount, tempoAt[64], tempos[64]; // quand le tempo change : à quelle mesure, et combien
    int     picked;         // l'image de la note cliquée
}
- (void)showSheet:(const SHEET *)newSheet;
- (NSSize)wanted;
- (CGFloat)xOf:(double)at;
- (double)atX:(CGFloat)x;   // et l'inverse
@end

// Le bord gauche, qui ne défile que de haut en bas : noms, clefs, armure et mesure
@interface scoreSide : NSView
{
    @public
    scorePaper *paper;
}
+ (CGFloat)widthFor:(const SHEET *)sheet;
@end

// La même partition mise en pages, pour l'imprimer : des systèmes qui remplissent la largeur, le titre en haut, les pages numérotées
@interface scorePages : scorePaper
{
    @public
    SHEET    *own;          // sa copie de la partition
    NSString *title, *subtitle;
    NSArray  *names;        // un par portée
    struct SCORE_LAYOUT *plan;
    void     *currentSystem;
    CGFloat   scale;        // de l'écran à la page
    CGFloat   nameW, left;  // la place des noms ; où commence la musique
    NSSize    laid;         // la page de cette mise en page
    int       pageCount;
}
- (id)initWithSheet:(const SHEET *)original; // nil : plus de mémoire
- (void)setTitle:(NSString *)aTitle subtitle:(NSString *)aSubtitle names:(NSArray *)someNames;
- (void)layOut:(NSSize)size;
@end

// La couleur d'une puce sur du papier : plus foncée que dans la table de mixage
extern int scoreInk(int chip);
extern NSString *scoreVoiceName(int chip, int number);
