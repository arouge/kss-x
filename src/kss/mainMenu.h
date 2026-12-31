/* miniPlayer */

#import <Cocoa/Cocoa.h>
#import "libKss.h"
#import "parametricEQ.h"

@class preferencesController; // Forward declaration of our controller subclass
//@class devicesController; // Forward declaration of our controller subclass
@class aboutWindow; // Forward declaration of our controller subclass
//@class mixerController; // Forward declaration of our controller subclass
@class exportwave;
@class kssPlayer;
@class equalizer;
//@class mixer;

@interface mainMenu : NSObject
{
    
    #define vdpSpeedKey @"vdpSpeedKey"
    
    /*
     #define mgsdrvKey @"loadMgs"
    #define kinrou5Key @"loadKinrou5"
    #define mpkKey    @"loadMpk"
    #define mpk103Key    @"loadMpk103"
    #define opxKey @"loadOpx"
     */
    //#define cpuKey @"cpuSpeed"
   /* #define masterVolumeKey @"masterVolume"
    #define psgVolumeKey  @"psgVolume"
    #define sccVolumeKey  @"sccVolume"
    #define oplVolumeKey  @"oplVolume"
    #define opllVolumeKey @"opllVolume"
    */
    //#define psgMask @"psgMask"
    //#define sccMask @"sccMask"
    //#define oplMask @"oplMask"
    //#define opllMask @"opllMask"
    #define playTimeKey @"playTime"

    preferencesController        *_prefController;     // This will point to our window controller subclass
    exportwave                    *_exportwave;
    //devicesController            *_devController;
    aboutWindow                    *_aboutController;
    kssPlayer                    *_playerController;
    equalizer                   *_equalizer;
   // mixer                       *_mixerController;
    
    kssObject *myKSS;
    NSUserDefaults *defaults;
    NSInteger defaultPlayTime;
    NSString *m_fileName;
}

- (IBAction)volumeHigh:(id)sender;
- (IBAction)volumeLow:(id)sender;
- (IBAction)replaySong:(id)sender;
- (IBAction)displayPlayer:(id)sender;
//- (IBAction)displayMixer:(id)sender;
- (IBAction)displayAboutBox:(id)sender;
- (IBAction)displayPreferencesWindow:(id)sender;
- (IBAction)displayExport:(id)sender;
- (IBAction)displayEqualizer:(id)sender;
- (void)showEffects;            // du rack : devant, qu'elle soit ouverte ou non
- (void)toggleEqualizerBypass;
- (IBAction)displayMixer:(id)sender;

- (IBAction)miniPlayerOpenKSS:(id)sender;
- (IBAction)updateCheck:(id)sender;

//- (BOOL)application:NSApplication openFile:(NSString *)filename;
- (void)setTrack:(NSInteger)trackNumber;
- (void)setfile:(NSString *)fileName;
- (void)timeUpdated;
- (void)seekTo:(int)seconds;     // la barre de progression du lecteur
- (void)songMoved:(int)seconds;  // du moteur : arrivé
- (void)togglePause;
- (void)setVdpSpeed:(NSInteger)vdpSpeed;
- (void)setDefaultPlayTime:(NSInteger)time;
- (NSInteger)defaultPlayTime;
- (void)resetTime;
- (void)equalizerSetting;
-(void)volumeChange:(id)volume;
- (void)setEqualizerPoints:(const EqPoint *)points count:(int)count;
- (void)setEqualizerEnabled:(id)status;
- (void)setReverbWetness:(id)wetness;
- (NSNumber *)checkForUpdates;
- (void)promptForUpdateConsent;
- (void)setBusVolume:(id)bus;

@end
