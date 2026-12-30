// Les tables d'instruments : les noms des sons d'un synthétiseur, à la place de ceux du General MIDI.
// Une table chargée est recopiée dans Application Support/KSS-X/Instruments : elle reste là, même si le fichier d'origine s'en va.
//
// Trois sortes de fichiers :
//   .midnam  le format des fabricants, celui de Pro Tools, Digital Performer et Ardour (XML)
//   .ins     les « instrument definitions » de Cakewalk et Sonar, une ou plusieurs tables par fichier
//   .txt     un son par ligne, « 33 Fantasy ». [Nom] commence un groupe, # une remarque. Sans numéros, ils se suivent.
//            Les numéros partent de 1, ou de 0 si le fichier en contient un.

#import <Foundation/Foundation.h>

// Un son est un NSDictionary : @"program" (1 à 128), @"bank" (MSB * 128 + LSB, ou -1), @"name", et @"group" s'il en a un
@interface midiNames : NSObject

+ (NSArray *)fileTypes;

// Les tables d'un fichier : @"name" et @"sounds". Vide s'il n'y a rien à lire
+ (NSArray *)tablesInFile:(NSString *)path;

+ (NSArray *)names;                                  // celles qu'on a gardées, par ordre alphabétique
+ (NSArray *)soundsOf:(NSString *)name;              // nil si elle n'existe pas
+ (NSString *)keep:(NSArray *)sounds as:(NSString *)name; // renvoie le nom donné, nil en cas d'échec

// Le son de la table qui remplace un instrument de l'OPLL (1-15), d'après son nom. nil si rien n'y ressemble
+ (NSDictionary *)soundLike:(int)instrument in:(NSString *)name;

+ (void)forget:(NSString *)name;

// Ne garde que ce qui a la bonne forme : les patchs enregistrés contiennent aussi des tables
+ (NSArray *)check:(id)sounds;

@end
