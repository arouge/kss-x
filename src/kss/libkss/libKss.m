
#import "libKss.h"
#import "kssmidi.h"
#import <pthread.h>
#include <mach/mach_time.h>

// Bus du mixeur (garder identique à busCount dans CAOutputUnit.m) :
// 4 PSG/SNG + 5 SCC + 15 OPLL + 15 OPL + 2 DAC en mono, puis les 42 voies de la MoonSound en stéréo
#define MONO_BUSES  41
#define TOTAL_BUSES (MONO_BUSES + OPL4_VOICES)
#define TOTAL_CHANNELS (MONO_BUSES + OPL4_VOICES * 2)
#define MAX_BUFFER 4096

// Deux buffers, un canal après l'autre. Relu aussi par la table de mixage (mixingDesk.m).
float ch_out_f[2][TOTAL_CHANNELS][MAX_BUFFER];

// Balance de chaque voie MoonSound, de -1 (gauche) à 1 (droite). Réglée par la table de mixage.
float opl4_balance[OPL4_VOICES];

// Bus que les solos de la table de mixage font taire
BOOL bus_silenced[TOTAL_BUSES];

// NO : ce buffer ne contient que du silence pour la MoonSound
static BOOL moonInBuffer[2];

// L'instant où commencera à s'entendre le buffer qu'on calcule, pour dater les notes MIDI
static volatile uint64_t nextBufferTime;

@implementation kssObject

- (void)makeThreadRealtime {
    double periodInSeconds = (double)[self bufferSize] / 44100.0; // Environ 0.010s pour 470 samples
    
    thread_time_constraint_policy_data_t policy;
    const uint64_t nanosecondsPerSecond = 1000000000;
    
    // On convertit en cycles CPU (unité Mach)
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    double ratio = (double)tb.denom / (double)tb.numer;

    policy.period = (uint32_t)(periodInSeconds * nanosecondsPerSecond * ratio);
    policy.computation = (uint32_t)(0.002 * nanosecondsPerSecond * ratio); // On réserve 2ms (ton calcul fait 0.4ms)
    policy.constraint = policy.period;
    policy.preemptible = YES;

    thread_policy_set(mach_thread_self(), THREAD_TIME_CONSTRAINT_POLICY, (thread_policy_t)&policy, THREAD_TIME_CONSTRAINT_POLICY_COUNT);
}

- (instancetype)initWithCoordinator:(id)coordinator {
    m_updateSemaphore = dispatch_semaphore_create(1);
    m_frameRate = 44100;
    self = [super init];
    if (self) {
        self.coordinator = coordinator;
        kssplay = KSSPLAY_new((int)m_frameRate, 2, 16);
        KSSPLAY_set_device_quality(kssplay,EDSC_PSG,YES);
        KSSPLAY_set_device_quality(kssplay,EDSC_SCC,YES);
        KSSPLAY_set_device_quality(kssplay,EDSC_OPL,YES);
        KSSPLAY_set_device_quality(kssplay,EDSC_OPLL,YES);

        // MoonSound : ROM d'ondes YRW801 (2 Mo), facultative. Cherchée dans l'application, puis dans Application Support/KSS-X
        NSString *rom = [[NSBundle mainBundle] pathForResource:@"yrw801" ofType:@"rom"];
        if (rom == nil) {
            NSString *support = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject];
            rom = [support stringByAppendingPathComponent:@"KSS-X/yrw801.rom"];
        }
        if (KSSPLAY_load_opl4_rom(kssplay, [rom fileSystemRepresentation]) != 0) {
            NSLog(@"MoonSound : pas de ROM d'ondes (%@)", rom);
        }
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
        _audioQueue = dispatch_queue_create("org.city-hunter.kss.render", attr);
    }
    return self;
}

-(void)applyKssSettings
{
    
    if([self fileOpen])
    {
        KSSPLAY_set_channel_mask(kssplay,EDSC_PSG,(int)m_psgMask);
        KSSPLAY_set_channel_mask(kssplay,EDSC_SCC,(int)m_sccMask);
        KSSPLAY_set_channel_mask(kssplay,EDSC_OPL,(int)m_oplMask);
        KSSPLAY_set_channel_mask(kssplay,EDSC_OPLL,(int)m_opllMask);
        KSSPLAY_set_channel_mask(kssplay,EDSC_OPL4_FM,(uint32_t)m_opl4FmMask);
        KSSPLAY_set_channel_mask(kssplay,EDSC_OPL4_WAVE,(uint32_t)m_opl4WaveMask);
    }
}
-(NSInteger)defaultPlayTime
{
    return m_defaultPlayTime;
}

- (void)setDefaultPlayTime:(NSInteger)defaultPlayTime
{
    m_defaultPlayTime = defaultPlayTime;
}


-(NSInteger)sccMask
{
    return m_sccMask;
}

-(NSInteger)psgMask
{
    return m_psgMask;
}


-(void)setPsgMask:(NSInteger)psgMask
{
    m_psgMask = psgMask;
    KSSPLAY_set_channel_mask(kssplay,EDSC_PSG,(int)m_psgMask);
}

-(void)setSccMask:(NSInteger)sccMask
{
    m_sccMask = sccMask;
    KSSPLAY_set_channel_mask(kssplay,EDSC_SCC,(int)m_sccMask);
    
}

-(void)setOplMask:(NSInteger)oplMask
{
       m_oplMask = oplMask;
    
    KSSPLAY_set_channel_mask(kssplay,EDSC_OPL,(int)m_oplMask);
}

-(void)setOpllMask:(NSInteger)opllMask
{
    m_opllMask = opllMask;
    
    KSSPLAY_set_channel_mask(kssplay,EDSC_OPLL,(int)m_opllMask);
}

-(NSInteger)opl4FmMask   { return m_opl4FmMask; }
-(NSInteger)opl4WaveMask { return m_opl4WaveMask; }

-(void)setOpl4FmMask:(NSInteger)mask
{
    m_opl4FmMask = mask;
    KSSPLAY_set_channel_mask(kssplay,EDSC_OPL4_FM,(uint32_t)m_opl4FmMask);
}

-(void)setOpl4WaveMask:(NSInteger)mask
{
    m_opl4WaveMask = mask;
    KSSPLAY_set_channel_mask(kssplay,EDSC_OPL4_WAVE,(uint32_t)m_opl4WaveMask);
}

- (NSInteger)fileOpen
{
    return m_fileOpen;
}

- (void)setFileOpen:(NSInteger)status
{
    m_fileOpen = status;
}

- (NSString *)kssFile
{
    return m_kssFile;
}


- (BOOL)setKssFile:(NSString *)kssFile
{
    char fileNameC[256];
    
    if(![kssFile isEqualToString:m_kssFile])
    {
            (void)strncpy(fileNameC,[kssFile UTF8String], sizeof(fileNameC));
            m_kssFile = [kssFile copy];
            
            if((kss=KSS_load_file(fileNameC))==NULL)
            {
                m_kssFile = [kssFile copy];
                m_fileOpen = 1;
            }
            else
            {
                m_fileOpen = 0;
            }
        }
    [self setFileOpen:1];
    return m_fileOpen;
}


-(NSInteger)size
{
    return kss->init_adr;
}

-(NSInteger)masterVolume
{
    return m_masterVolume;
}

-(BOOL)isRunning
{
    return [m_OutputUnit isRunning];
}

-(void)changeMasterVolume:(NSInteger)masterVolume
{
    m_masterVolume = masterVolume;
    KSSPLAY_set_master_volume(kssplay,(int)m_masterVolume);
}

-(void)changeSccVolume:(NSInteger)sccVolume
{
    m_sccVolume = sccVolume;
    KSSPLAY_set_device_volume(kssplay,EDSC_SCC,(int)m_sccVolume);
       
}

-(void)changeOplVolume:(NSInteger)oplVolume
{
    m_oplVolume = oplVolume;
    KSSPLAY_set_device_volume(kssplay,EDSC_OPL,(int)m_oplVolume);
}

-(void)changeOpllVolume:(NSInteger)opllVolume
{
    m_opllVolume = opllVolume;
    
    KSSPLAY_set_device_volume(kssplay,EDSC_OPLL,(int)m_opllVolume);
}

- (void)setVdpSpeed:(NSInteger)vdpSpeed
{
    m_vdpSpeed = vdpSpeed;
    
    if(m_fileOpen)
    {
        if(m_vdpSpeed == 0)
        {
            kssplay->vsync_freq = kssplay->kss->pal_mode?50:60;
        }
        else
            kssplay->vsync_freq = (int)m_vdpSpeed;
    }
    KSSPLAY_reset(kssplay,(int)m_songNumber,(int)m_cpuSpeed) ;
}

- (NSInteger)getVdpSpeed
{
    return m_vdpSpeed;
}

- (void)setFrameRate:(NSInteger )frameRate
{
  
}

- (NSInteger)songNumber
{
    return m_songNumber;
}

- (void)setSongNumber:(NSInteger)songNumber
{
    songShouldChange = false;
    m_songNumber = songNumber;

    songShouldChange = true;
    [self updateKss:0];
}

- (NSInteger)playTime
{
    return m_playTime;
}

- (void)setPlayTime:(NSInteger)playTime
{
    m_playTime = playTime;
}


- (NSInteger)bufferSize
{
    return m_bufferSize;
}


- (void)setBufferSize:(NSInteger)bufferSize
{
    m_bufferSize = bufferSize;
}

- (void)updateKss:(BOOL)total
{
    // Si déjà en cours, on quitte immédiatement
    if (dispatch_semaphore_wait(m_updateSemaphore, DISPATCH_TIME_NOW) != 0) {
            return;
        }
    
    // On verrouille
    self.isUpdatingKss = YES;

    kssplay->opll_stereo = 0;
    if(m_fileOpen)
    {
        KSSPLAY_set_data(kssplay, kss);
        if(m_vdpSpeed == 0) {
            kssplay->vsync_freq = kssplay->kss->pal_mode ? 50 : 60;
        } else {
            kssplay->vsync_freq = (int)m_vdpSpeed;
        }
        
        KSSPLAY_reset(kssplay, (int)m_songNumber, (int)m_cpuSpeed);
        shouldReadNote = true;
    }
    
    m_playTime = 0;
    [self setPlayTime:0];
    framePlayed = 0;
    m_framesDone = 0;
     
    if(![m_OutputUnit isRunning]) {
        [self togglePause];
    }

    // On libère le verrou à la fin
    self.isUpdatingKss = NO;
    dispatch_semaphore_signal(m_updateSemaphore);
}

- (void)createAudio // Create and start Audio
{
    shortMax = 1.0f / ((float) 0x7fff);
    m_moreToDo = true;
    
    m_OutputUnit = [[CAOutputUnit alloc] init];

    myAudioProperty.mChannelsPerFrame = 2;
    myAudioProperty.mBitsPerChannel = 32;
    myAudioProperty.mBytesPerFrame = 4;
    myAudioProperty.mBytesPerPacket = 4;
    
    #ifdef __BIG_ENDIAN__
        myAudioProperty.mFormatFlags = kLinearPCMFormatFlagIsFloat | kAudioFormatFlagIsBigEndian | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved;
    #else
       myAudioProperty.mFormatFlags = kLinearPCMFormatFlagIsFloat | kLinearPCMFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved;
    #endif
    
    myAudioProperty.mFormatID = kAudioFormatLinearPCM;
    myAudioProperty.mFramesPerPacket = 1;
    myAudioProperty.mSampleRate = m_frameRate;
    
    returnedValue = [m_OutputUnit setDesiredFormat:myAudioProperty];

    [m_OutputUnit setDelegate:self];
    
    [m_OutputUnit start];
    
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

        // 1. On prépare les valeurs par défaut proprement (ne s'inscrit pas sur le disque)
        NSMutableDictionary *defaultPrefs = [NSMutableDictionary dictionary];
        for (int i = 0; i < 14; i++) {
            NSString *key = [NSString stringWithFormat:@"opllPan_%d", i];
            [defaultPrefs setObject:@3 forKey:key]; // Par défaut : Centre (3)
        }
        [defaults registerDefaults:defaultPrefs];
        
        m_fileOpen = 0;
}

-(void)play
{
    [m_OutputUnit start];
}

-(void)pause
{
    [m_OutputUnit stop];
    [kssMidi silence];
    KSSPLAY_resume_midi(kssplay); // à la reprise, les notes tenues repartent
}

-(void)togglePause
{
    if([m_OutputUnit isRunning])
       [self pause];
    else
        [m_OutputUnit start];
}

-(void)setMoreToDo:(NSInteger)value
{
    m_moreToDo = value;
}

-(NSInteger)moreToDo
{
    return m_moreToDo;
}

-(void)setFadeOutTime:(int)fadeTime
{
    fadeOutTime = fadeTime;
}

- (void)setSongTime:(int)songTime
{
    m_songTime = songTime;
}

-(KMZ80_CONTEXT)context
{
    return kssplay->vm->context;
}

-(OPL *)opl
{
    return kssplay->vm->opl;
}

-(SNG *)sng
{
    return kssplay->vm->sng;
}

-(OPLL *)opll
{
    return kssplay->vm->opll;
}

-(SCC *)scc
{
    return kssplay->vm->scc;
}

-(PSG *)psg
{
    return kssplay->vm->psg;
}

- (id)generateBuffer
{
    [self applyKssSettings];
    
    int bSize = (int)[self bufferSize];
    if (bSize > MAX_BUFFER) bSize = MAX_BUFFER;
    
    // Le buffer "en attente"
    int buf = whichBuffer;
    float (*dest)[MAX_BUFFER] = ch_out_f[buf];
    
    // Pré-calcul de l'inverse pour remplacer la division par une multiplication
    const float inv32768 = 1.0f / 32768.0f;
    BOOL moon = NO;
    
    for (int n = 0; n < bSize; n++) {
        // Un échantillon à la fois : pas de gros tableau sur la pile
        KSSPLAY_PER_CH_OUT raw;
        KSSPLAY_calc_per_ch(kssplay, &raw, 1);
        
        // --- MAPPING DU PSG ou SNG ---
        for (int i = 0; i < 3; i++) dest[i][n] = ((float)raw.psg[i] + (float)raw.sng[i]) * inv32768;
        dest[3][n] = (float)raw.sng[3] * inv32768;
        
        // --- MAPPING DU SCC ---
        for (int i = 0; i < 5; i++) dest[4 + i][n] = (float)raw.scc[i] * inv32768;
        
        // --- MAPPING DE L'OPLL / FM-PAC, puis DE L'OPL / Music Module ---
        for (int i = 0; i < 15; i++) dest[9 + i][n]  = (float)raw.opll[i] * inv32768;
        for (int i = 0; i < 15; i++) dest[24 + i][n] = (float)raw.opl[i]  * inv32768;
        
        // --- MAPPING DU DAC ---
        dest[39][n] = (float)raw.dac[0] * inv32768;
        dest[40][n] = (float)raw.dac[1] * inv32768;
        
        // --- MAPPING DE LA MOONSOUND : 18 voies FM puis 24 voies d'ondes, gauche et droite ---
        float voices[OPL4_VOICES * 2];
        if (KSSPLAY_get_opl4_voices(kssplay, voices)) {
            if (!moon) { // première note du buffer : silence avant elle
                moon = YES;
                for (int i = 0; i < OPL4_VOICES * 2; i++) memset(dest[MONO_BUSES + i], 0, sizeof(dest[0]));
            }
            for (int i = 0; i < OPL4_VOICES * 2; i++) dest[MONO_BUSES + i][n] = voices[i] * inv32768;
        }
    }
    if (!moon && moonInBuffer[buf]) memset(dest[MONO_BUSES], 0, sizeof(dest[0]) * OPL4_VOICES * 2);
    moonInBuffer[buf] = moon;
    
    // --- FONDU DE FIN ---
    if (kssFadeGain(m_framesDone + bSize, m_songTime, fadeOutTime) < 1.0f) {
        int channels = moon ? TOTAL_CHANNELS : MONO_BUSES;
        for (int n = 0; n < bSize; n++) {
            float gain = kssFadeGain(m_framesDone + n, m_songTime, fadeOutTime);
            for (int i = 0; i < channels; i++) dest[i][n] *= gain;
        }
    }
    // --- NOTES MIDI --- : ce buffer est calculé un peu avant d'être entendu, elles partent donc avec leur heure
    static ROUTE_EVENT events[1024];
    int count = KSSPLAY_take_midi(kssplay, events, 1024);
    uint64_t start = nextBufferTime;
    if (count > 0) [kssMidi playEvents:events count:count from:start];
    [kssMidi fade:kssFadeGain(m_framesDone + bSize, m_songTime, fadeOutTime) at:start];
    
    m_framesDone += bSize;
    
    // 5. Mise à jour du timing pour l'UI / Progress Bar
    framePlayed += bSize;
    if (framePlayed >= m_frameRate) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [_coordinator timeUpdated];
        });
        framePlayed -= m_frameRate;
    }
 
    return nil;
}

- (void)outputUnit:(CAOutputUnit *)outputUnit
     requestFrames:(UInt32)inNumberFrames
         busNumber:(UInt32)inBusNumber
              data:(AudioBufferList *)ioData
             flags:(AudioUnitRenderActionFlags *)ioActionFlags
         timeStamp:(const AudioTimeStamp *)inTimeStamp
{
    UInt32 bSize = (UInt32)[self bufferSize];
    if (bSize > MAX_BUFFER) bSize = MAX_BUFFER;
    
    if (bSize == 0) {
        for (UInt32 side = 0; side < ioData->mNumberBuffers; side++)
            memset(ioData->mBuffers[side].mData, 0, ioData->mBuffers[side].mDataByteSize);
        return;
    }
    
    // Bus mono : un canal. Bus stéréo (MoonSound) : deux canaux, avec leur balance.
    BOOL stereo = inBusNumber >= MONO_BUSES;
    UInt32 firstChannel = stereo ? MONO_BUSES + (inBusNumber - MONO_BUSES) * 2 : inBusNumber;
    UInt32 sides = stereo && ioData->mNumberBuffers > 1 ? 2 : 1;
    float balance = stereo ? opl4_balance[inBusNumber - MONO_BUSES] : 0.0f;
    
    UInt32 currentPos = 0;
    BOOL currentBuf = whichBuffer;
    BOOL needBuffer = NO;
    
    for (UInt32 side = 0; side < sides; side++) {
        float *out = (float *)(ioData->mBuffers[side].mData);
        float cut = side ? -balance : balance; // vers la droite, on baisse la gauche, et inversement
        float gain = cut > 0.0f ? 1.0f - cut : 1.0f;
        if (bus_silenced[inBusNumber]) gain = 0.0f;
        
        currentPos = position;
        currentBuf = whichBuffer;
        needBuffer = NO;
        const float *in = ch_out_f[!currentBuf][firstChannel + side];
        
        for (UInt32 i = 0; i < inNumberFrames; i++) {
            if (currentPos >= bSize) {
                currentPos = 0;
                currentBuf = !currentBuf;
                in = ch_out_f[!currentBuf][firstChannel + side];
                needBuffer = YES;
            }
            out[i] = in[currentPos++] * gain;
        }
    }
    
    // Dernier bus : on bascule d'abord, on calcule ensuite (sinon generateBuffer peut écrire dans le buffer en cours de lecture)
    if (inBusNumber == TOTAL_BUSES - 1) {
        position = currentPos;
        whichBuffer = currentBuf;
        if (needBuffer) {
            // Le buffer d'avant commence à l'échantillon inNumberFrames - currentPos ; celui-ci viendra juste après lui
            uint64_t now = (inTimeStamp->mFlags & kAudioTimeStampHostTimeValid) && inTimeStamp->mHostTime ? inTimeStamp->mHostTime : kssHostNow();
            double wait = ((double)inNumberFrames - (double)currentPos + (double)bSize) / (double)m_frameRate;
            nextBufferTime = now + kssHostTicks(wait > 0 ? wait : 0);
            dispatch_async(_audioQueue, ^{
                [self generateBuffer];
            });
        }
    }
}

-(NSInteger)getPsgMask
{
   return m_psgMask;
}

-(NSInteger)getSccMask
{
   return m_sccMask;
}

-(NSInteger)oplMask
{
   return m_oplMask;
}

-(NSInteger)opllMask
{
   return m_opllMask;
}

-(void)setPlayerAddress:(id)playerAddress
{
    
    m_playerController = playerAddress;
}

-(void)volumeChange:(id)volume
{
    [m_OutputUnit volumeChange:volume];
}


- (void)setEqualizerPoints:(const EqPoint *)points count:(int)count
{
    [m_OutputUnit setEqualizerPoints:points count:count];
}

- (void)setEqualizerEnabled:(id)status
{
    [m_OutputUnit setEqualizerEnabled: status];
}

- (void)setReverbWetness:(id)wetness
{
    [m_OutputUnit setReverbWetness:wetness];
}

- (void)setBusVolume:(id)bus
{
    [m_OutputUnit setBusVolume:bus];
}
@end

