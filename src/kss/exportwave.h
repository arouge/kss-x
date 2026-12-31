// La fenêtre « Export » : une liste de lecture en fichiers WAV.
// Entièrement dessinée en code, il n'y a plus de fichier .xib.

#import <Cocoa/Cocoa.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AudioUnit/AudioUnit.h>
#import "kssplay.h"
#import "effectChain.h"

#define TOTAL_CHANNELS 45 // 4 PSG/SNG + 5 SCC + 15 OPLL + 15 OPL + 2 DAC + 4 MoonSound
#define EXPORT_CHUNK_SIZE 4096

@class exportView;

@interface exportwave : NSWindowController
{
    exportView      *view;
    
    // --- Choix ---
    NSArray         *m3uArray;
    NSString        *folder;
    
    // --- État ---
    BOOL            exporting;      // fil principal seulement
    volatile BOOL   stopAsked;      // lu par le fil d'export
    
    // --- KSS ---
    KSSPLAY         *kssplay;
    int             frequency;
    
    // --- Graph Audio ---
    AudioUnit       m_MixerUnit;
    CHAIN           *chain;         // les effets du rack
    
    // --- Buffer de render ---
    float           m_ChunkBuffer[EXPORT_CHUNK_SIZE][TOTAL_CHANNELS];
    int             m_CurrentChunkOffset;
}

// nibName est ignoré : il reste pour que mainMenu.m n'ait pas à changer
- (instancetype)initWithWindowNibName:(NSString *)nibName;

- (void)choosePlaylist;
- (void)chooseFolder;
- (void)exportOrStop;
- (void)showInFinder;

- (BOOL)openPlaylist:(NSString *)path;  // m3u, k3u ou zip ; NO s'il n'y a rien à exporter
- (void)useFolder:(NSString *)path;

@end
