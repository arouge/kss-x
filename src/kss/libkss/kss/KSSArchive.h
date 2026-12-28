#import <Foundation/Foundation.h>

// Fichiers dans un .zip, lus en mémoire. Un fichier du zip a un chemin virtuel : /Musique/Goemon.zip/Goemon.kss
// KSS_load_file accepte ces chemins tels quels.
@interface KSSArchive : NSObject

// Vrai si le chemin est un fichier zip.
+ (BOOL)isArchive:(NSString *)path;

// Chemins virtuels des fichiers du zip qui ont une de ces extensions (en minuscules), triés par nom.
+ (NSArray *)filesInArchive:(NSString *)path withExtensions:(NSArray *)extensions;

// Le fichier à ouvrir : une .k3u s'il y en a une, sinon une .m3u, sinon un .kss, sinon une autre musique. nil si rien.
+ (NSString *)fileToOpenInArchive:(NSString *)path;

// Première liste de lecture du zip (.k3u de préférence, sinon .m3u), ou nil.
+ (NSString *)playlistInArchive:(NSString *)path;

// Contenu d'un fichier, normal ou dans un zip. À utiliser à la place de dataWithContentsOfFile: et stringWithContentsOfFile:
+ (NSData *)dataWithContentsOfFile:(NSString *)path;
+ (NSString *)stringWithContentsOfFile:(NSString *)path;

@end
