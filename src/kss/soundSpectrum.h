// Le spectre de ce qu'on entend : pris en bout de chaîne, après la table, l'égaliseur et la réverbération.
// Seul le volume général n'y est pas : baisser les haut-parleurs ne doit pas vider l'image.

#import <Cocoa/Cocoa.h>
#import "libKss.h"

@interface soundSpectrum : NSObject

// À appeler une fois, juste après [myKSS createAudio]
+ (void)installWithEngine:(kssObject *)engine;

// Hauteur de chaque barre, de 0 à 1, des graves aux aigus. NO : aucun son nouveau depuis la dernière fois.
+ (BOOL)readBars:(float *)bars count:(int)count;

// Le même, entre deux fréquences, pour le fond de l'égaliseur. Chacun son tour : l'un ne prive pas l'autre.
+ (BOOL)readHeights:(float *)heights count:(int)count from:(float)lowest to:(float)highest;

@end
