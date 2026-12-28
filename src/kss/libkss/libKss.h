#import <Cocoa/Cocoa.h>
#import "CAOutputUnit.h"

#import "kssplay.h"
#import "AUDIOToolbox.h"

@interface kssObject : NSObject
{
    // Cette constante est utilisee pour convertir un short en float.
    float shortMax ; //= 1.0f / ((float) 0x7fff);
        
    // Drivers load
    
    bool loadMgs;
    bool loadKinrou;
    bool loadMpk;
    bool loadMpk103;
    bool loadOpx;
    bool loadMbm;
    bool loadFmPac;
    bool bufferGenerated;
    
    dispatch_semaphore_t m_updateSemaphore;
    
    // Audio
    CAOutputUnit *m_OutputUnit;

    AudioStreamBasicDescription myAudioProperty;
    //short shortBuffer[2][MAX_RATE*2]; // Buffers interlaced up to 112Khz
    bool whichBuffer;
    bool m_moreToDo;
    int position;
    bool kssUpdated;
    id m_playerController;

    KSSPLAY_PER_CH_OUT ch_out[2][4096];
    
    int songShouldChange;
    long framePlayed;
    
    // KSS Libraries
    KSSPLAY *kssplay;
    KSS    *kss;
    
    dispatch_queue_t _audioQueue;
    
    ComponentResult    returnedValue;
    
    // Public Var (accessible via methods)
    NSInteger m_fileOpen;
    NSString *m_kssFile;
    NSInteger m_frameRate;
    NSInteger m_defaultPlayTime;
    NSInteger m_bufferSize;
    NSInteger m_playTime;
    NSInteger m_songNumber;
    NSInteger m_timePlayed;
    NSInteger m_vdpSpeed;
    NSInteger m_cpuSpeed;
    NSInteger m_masterVolume;
   // NSInteger m_psgVolume;
    NSInteger m_sccVolume;
    NSInteger m_oplVolume;
    NSInteger m_opllVolume;
    NSInteger m_psgMask;
    NSInteger m_sccMask;
    NSInteger m_oplMask;
    NSInteger m_opllMask;
    NSInteger m_opl4FmMask;
    NSInteger m_opl4WaveMask;
    NSString *m_m3uFileLocation;
    int fadeOutTime;
    int m_songTime;
    UInt32 mBusCount;

    int shouldReadNote;
}

- (instancetype)initWithCoordinator:(id)coordinator;

-(NSInteger)sccMask;
-(NSInteger)psgMask;
-(void)setPsgMask:(NSInteger)psgMask;
-(void)setSccMask:(NSInteger)sccMask;
-(void)setOplMask:(NSInteger)oplMask;

-(NSInteger)size;
-(BOOL)isRunning;
-(NSInteger)masterVolume;

-(void)setMoreToDo:(NSInteger)value;
-(NSInteger)moreToDo;

- (NSInteger)getVdpSpeed;

// nouvelles fonctions crees essentiellement pour l'export en wave.
-(NSInteger)defaultPlayTime;
- (void)setDefaultPlayTime:(NSInteger)defaultPlayTime;

//-(NSInteger)getPsgVolume;
-(NSInteger)getPsgMask;

//-(NSInteger)getSccVolume;
-(NSInteger)getSccMask;

//-(NSInteger)getOplVolume;
-(NSInteger)oplMask;

//-(NSInteger)getOpllVolume;

-(NSInteger)opllMask;

-(void)play;
-(void)pause;
-(void)togglePause;
-(void)setFadeOutTime:(int)fadeTime;
- (NSInteger)songNumber;
- (void)setSongNumber:(NSInteger)songNumber;
- (NSInteger)playTime;
- (void)setPlayTime:(NSInteger)playTime;
- (NSInteger)bufferSize;
- (void)setBufferSize:(NSInteger)bufferSize;
- (NSInteger)fileOpen;
- (void)setFileOpen:(NSInteger)status;
- (void)setVdpSpeed:(NSInteger)vdpSpeed;
//- (void)resetSong;
- (void)setSongTime:(int)songTime;

- (NSString *)kssFile;
- (BOOL)setKssFile:(NSString *)kssFile;

- (void)createAudio; // Create Audio Stuff
- (void)updateKss:(BOOL)complete; // Create KSS stuff
- (void)setBusVolume:(id)bus;

- (id)generateBuffer;
- (void)setPlayerAddress:(id)playerAddress;
-(void)setOpllMask:(NSInteger)opllMask;

// MoonSound : bit à 1 = voie muette
-(NSInteger)opl4FmMask;                     // 18 voies FM
-(void)setOpl4FmMask:(NSInteger)mask;
-(NSInteger)opl4WaveMask;                   // 24 voies d'ondes
-(void)setOpl4WaveMask:(NSInteger)mask;

-(PSG *)psg;
-(SCC *)scc;
-(OPLL *)opll;
-(SNG *)sng;
-(OPL *)opl;
-(KMZ80_CONTEXT)context;



// Propriété coordinator
@property (nonatomic, weak) id coordinator;
@property (atomic) BOOL isUpdatingKss;

-(void)volumeChange:(id)volume;
- (void)setEqualizerGain:(id)gain forSliderIndex:(int)index;
- (void)setEqualizerEnabled:(id)status;
- (void)setReverbWetness:(id)wetness;

@end
