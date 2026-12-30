// Les appareils MIDI de la baie de brassage : KSS-X leur envoie les notes des pistes qu'on y branche.
// KSS-X se présente aussi aux autres applications comme un appareil, pour jouer dans Logic ou GarageBand sans matériel.

#import <Foundation/Foundation.h>
#include "kssroute.h"

// Un appareil a été branché ou débranché (fil principal)
extern NSString * const kssMidiChanged;

@interface kssMidi : NSObject

// Ceux que macOS voit en ce moment. Chacun : @"id" (NSNumber) et @"name". Le premier est KSS-X lui-même, id 0.
+ (NSArray *)devices;

// channel : 1 à 16. program : 1 à 128, ou 0 pour ne rien changer sur l'appareil. volume : 0 à 127
// bank : MSB * 128 + LSB, envoyée avec le son, ou -1 pour n'en envoyer aucune
// follow : le morceau choisit les sons à mesure ; program n'est alors que celui du début
// name sert à retrouver un appareil dont l'id a changé. nil : la place est libre
+ (void)setSlot:(int)slot device:(int)identifier name:(NSString *)name channel:(int)channel bank:(int)bank program:(int)program follow:(BOOL)follow volume:(int)volume;
+ (BOOL)isPresent:(int)slot;

+ (void)playEvents:(const ROUTE_EVENT *)events count:(int)count from:(uint64_t)hostTime; // hostTime : celui de l'échantillon 0
+ (void)fade:(float)gain at:(uint64_t)hostTime;  // le fondu de fin, 1 : aucun
+ (void)silence;                                 // tout relâcher, tout de suite
+ (void)test:(int)slot;                          // une note, pour vérifier la liaison

@end

// Le temps de macOS, et sa conversion
extern uint64_t kssHostNow(void);
extern uint64_t kssHostTicks(double seconds);
