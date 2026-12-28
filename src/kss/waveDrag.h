// Glisser un morceau de la liste vers le Finder : il y devient un fichier WAV,
// ou, avec la touche Option, un dossier avec un WAV par voix.
// Le son est celui qu'on entend : volumes, panoramiques, mutes, solos, égaliseur, réverbération et vitesse VDP.
// Seul le volume général est ignoré : il règle les haut-parleurs, pas la musique.

#import <Cocoa/Cocoa.h>
#import "libKss.h"

// Envoyée sur le fil principal quand l'avancement d'un export change
extern NSString * const waveDragProgressed;

@interface waveDrag : NSObject <NSFilePromiseProviderDelegate>
{
    NSOperationQueue *queue;
}

// Ce que les voix séparées gardent de la table de mixage et d'Effects. Réglé dans les Preferences.
typedef enum { VoiceVolume = 0, VoicePan, VoiceEQ, VoiceReverb, VoiceFade, VoiceOptionCount } VoiceOption;

// À appeler une fois, juste après [myKSS createAudio]
+ (void)installWithEngine:(kssObject *)engine;

+ (BOOL)keeps:(VoiceOption)option;
+ (void)setKeeps:(BOOL)keeps option:(VoiceOption)option;

// Ce que la liste doit donner au presse-papiers du glisser. Les réglages sont relevés à cet instant.
// name : le nom du fichier ou du dossier, sans extension.
// Le fondu, en secondes lui aussi, vient après la durée.
+ (id<NSPasteboardWriting>)writerForTrack:(NSDictionary *)track name:(NSString *)name duration:(int)seconds fade:(int)fade voices:(BOOL)voices;

// De 0 à 1, ou -1 si ce morceau n'est pas en cours d'export
+ (double)progressOfTrack:(NSDictionary *)track;

@end
