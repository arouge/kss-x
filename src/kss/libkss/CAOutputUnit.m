//
// CAOutputUnit.m
//
// Created by Alex Rouge

#import "CAOutputUnit.h"

// ---------------------------------------------------------------------------
// Listener : changement de périphérique de sortie par défaut
// ---------------------------------------------------------------------------
static OSStatus onDefaultDeviceChanged(AudioObjectID inObjectID,
                                       UInt32 inNumberAddresses,
                                       const AudioObjectPropertyAddress inAddresses[],
                                       void *inClientData)
{
    CAOutputUnit *output = (__bridge CAOutputUnit *)inClientData;

    AudioDeviceID newDeviceID;
    UInt32 size = sizeof(AudioDeviceID);
    AudioObjectPropertyAddress address = {
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };

    OSStatus err = AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, NULL, &size, &newDeviceID);

    if (err == noErr) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [output setOutputDevice:newDeviceID];
        });
    }
    return err;
}

// ---------------------------------------------------------------------------
@implementation CAOutputUnit
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// Render callback : délègue la génération audio
// ---------------------------------------------------------------------------
static OSStatus CAOutputUnitRenderProc(void *inRefCon,
                                       AudioUnitRenderActionFlags *ioActionFlags,
                                       const AudioTimeStamp *inTimeStamp,
                                       UInt32 inBusNumber,
                                       UInt32 inNumberFrames,
                                       AudioBufferList *ioData)
{
    CAOutputUnit *self = (__bridge CAOutputUnit *)inRefCon;
    
    /*
     [self->m_Delegate outputUnit:self
     requestFrames:inNumberFrames
     busNumber:inBusNumber
     data:ioData
     flags:ioActionFlags
     timeStamp:inTimeStamp];
     */
    
    self->m_DelegateIMP(self->m_Delegate,
                        @selector(outputUnit:requestFrames:busNumber:data:flags:timeStamp:),
                        self,
                        inNumberFrames,
                        inBusNumber,
                        ioData,
                        ioActionFlags,
                        inTimeStamp);
    
    return noErr;
}


// ---------------------------------------------------------------------------
// Utilitaire d'erreur fatale
// ---------------------------------------------------------------------------
static void CheckError(OSStatus error, const char *operation)
{
    if (error == noErr) return;
    
    char errorString[20];
    *(UInt32 *)(errorString + 1) = CFSwapInt32HostToBig(error);
    if (isprint(errorString[1]) && isprint(errorString[2]) &&
        isprint(errorString[3]) && isprint(errorString[4]))
    {
        errorString[0] = errorString[5] = '\'';
        errorString[6] = '\0';
    }
    else
        sprintf(errorString, "%d", (int)error);
    
    fprintf(stderr, "Error: %s (%s)\n", operation, errorString);
    exit(1);
}

// ---------------------------------------------------------------------------
- (void)dealloc
{
    if (m_Graph) {
        AUGraphStop(m_Graph);
        AUGraphUninitialize(m_Graph);
        AUGraphClose(m_Graph);
        DisposeAUGraph(m_Graph);
        m_Graph = NULL;
    }
    [super dealloc];
}

// ---------------------------------------------------------------------------
- (void)matchFormat
{
    [self setDesiredFormat:[self deviceFormat]];
}

// ---------------------------------------------------------------------------
// Construction du graph (appelé une seule fois, à la demande)
// ---------------------------------------------------------------------------
- (AudioUnit)outputUnit
{
    if (m_OutputUnit == nil)
    {
        CheckError(NewAUGraph(&m_Graph), "NewAUGraph failed");
        
        // 1. Décrire les nœuds
        AudioComponentDescription mixerDesc  = {kAudioUnitType_Mixer,  kAudioUnitSubType_MultiChannelMixer, kAudioUnitManufacturer_Apple, 0, 0};
        AudioComponentDescription eqDesc     = {kAudioUnitType_Effect, kAudioUnitSubType_GraphicEQ,         kAudioUnitManufacturer_Apple, 0, 0};
        AudioComponentDescription reverbDesc = {kAudioUnitType_Effect, kAudioUnitSubType_Reverb2,           kAudioUnitManufacturer_Apple, 0, 0};
        AudioComponentDescription outputDesc = {kAudioUnitType_Output, kAudioUnitSubType_HALOutput,         kAudioUnitManufacturer_Apple, 0, 0};
        
        CheckError(AUGraphAddNode(m_Graph, &outputDesc, &m_OutputNode), "Add OutputNode failed");
        CheckError(AUGraphAddNode(m_Graph, &reverbDesc, &m_ReverbNode), "Add ReverbNode failed");
        CheckError(AUGraphAddNode(m_Graph, &eqDesc,     &m_EQNode),     "Add EQNode failed");
        CheckError(AUGraphAddNode(m_Graph, &mixerDesc,  &m_MixerNode),  "Add MixerNode failed");
        
        // 2. Ouvrir le graph (instancie les AUs)
        CheckError(AUGraphOpen(m_Graph), "AUGraphOpen failed");
        
        // 3. Récupérer les instances
        CheckError(AUGraphNodeInfo(m_Graph, m_OutputNode, NULL, &m_OutputUnit), "Get OutputUnit failed");
        CheckError(AUGraphNodeInfo(m_Graph, m_EQNode,     NULL, &m_EQUnit),     "Get EQUnit failed");
        CheckError(AUGraphNodeInfo(m_Graph, m_ReverbNode, NULL, &m_ReverbUnit), "Get ReverbUnit failed");
        CheckError(AUGraphNodeInfo(m_Graph, m_MixerNode,  NULL, &m_MixerUnit),  "Get MixerUnit failed");
        
        // 4. Périphérique de sortie par défaut
        AudioDeviceID defaultDevice = kAudioObjectUnknown;
        UInt32 propSize = sizeof(defaultDevice);
        AudioObjectPropertyAddress addr = {
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyElementMain
        };
        AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, 0, NULL, &propSize, &defaultDevice);
        AudioUnitSetProperty(m_OutputUnit,
                             kAudioOutputUnitProperty_CurrentDevice,
                             kAudioUnitScope_Global, 0,
                             &defaultDevice, sizeof(defaultDevice));
        
        // 5. Configurer le mixer
        // 0-3 PSG/SNG, 4-8 SCC, 9-23 OPLL, 24-38 OPL, 39-40 DAC : mono
        // 41-58 MoonSound FM (18 voies), 59-82 MoonSound ondes (24 voies) : stéréo
        const UInt32 firstStereoBus = 41;
        UInt32 busCount = 83; // identique à TOTAL_BUSES dans libKss.m
        CheckError(AudioUnitSetProperty(m_MixerUnit,
                                        kAudioUnitProperty_ElementCount,
                                        kAudioUnitScope_Input, 0,
                                        &busCount, sizeof(busCount)),
                   "Set Mixer Bus Count failed");
        
        AudioStreamBasicDescription asbd = [self desiredFormat];
        
        AudioStreamBasicDescription monoInFormat = asbd;
        monoInFormat.mChannelsPerFrame = 1;
        monoInFormat.mBytesPerPacket   = sizeof(Float32);
        monoInFormat.mBytesPerFrame    = sizeof(Float32);
        
        AudioStreamBasicDescription stereoInFormat = monoInFormat; // un tampon par côté
        stereoInFormat.mFormatFlags     |= kAudioFormatFlagIsNonInterleaved;
        stereoInFormat.mChannelsPerFrame = 2;
        
        for (UInt32 bus = 0; bus < busCount; bus++)
        {
            // Callback render pour chaque bus
            AURenderCallbackStruct inputProc;
            inputProc.inputProc       = CAOutputUnitRenderProc;
            inputProc.inputProcRefCon = (__bridge void *)(self);
            CheckError(AUGraphSetNodeInputCallback(m_Graph, m_MixerNode, bus, &inputProc),
                       "Set InputCallback failed");
            
            // Format d'entrée : mono, ou stéréo pour la MoonSound (ses voies ont déjà leur panoramique)
            const AudioStreamBasicDescription *inFormat = bus < firstStereoBus ? &monoInFormat : &stereoInFormat;
            CheckError(AudioUnitSetProperty(m_MixerUnit,
                                            kAudioUnitProperty_StreamFormat,
                                            kAudioUnitScope_Input, bus,
                                            inFormat, sizeof(*inFormat)),
                       "Mixer Input Format failed");
            
            UInt32 enable = 1;
            AudioUnitSetProperty(m_MixerUnit,
                                 kAudioOutputUnitProperty_EnableIO,
                                 kAudioUnitScope_Input, bus,
                                 &enable, sizeof(enable));
            // Volume et panoramique
            //AudioUnitSetParameter(m_MixerUnit, kMultiChannelMixerParam_Volume, kAudioUnitScope_Input, bus, 1.0f, 0);
            
            NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
                
                // 1. Restauration du VOLUME (Clé: vol-0, vol-1...)
                //    MoonSound : moonVol-0 à moonVol-41
                NSString *volKey = bus < firstStereoBus ? [NSString stringWithFormat:@"vol-%u", (unsigned int)bus]
                                                        : [NSString stringWithFormat:@"moonVol-%u", (unsigned int)(bus - firstStereoBus)];
                float savedVol = 1.0f; // Valeur par défaut (unité)
                
                if ([defaults objectForKey:volKey]) {
                    savedVol = [defaults floatForKey:volKey];
                }
                AudioUnitSetParameter(m_MixerUnit, kMultiChannelMixerParam_Volume, kAudioUnitScope_Input, bus, savedVol, 0);

                // 2. Restauration du PAN (Clé: pan-0, pan-1...)
                //    MoonSound : c'est une balance, appliquée dans libKss.m (opl4_balance)
                if (bus >= firstStereoBus) continue;
                NSString *panKey = [NSString stringWithFormat:@"pan-%u", (unsigned int)bus];
                float savedPan = 0.0f; // Valeur par défaut (centre)
                
                if ([defaults objectForKey:panKey]) {
                    savedPan = [defaults floatForKey:panKey];
                }
                AudioUnitSetParameter(m_MixerUnit, kMultiChannelMixerParam_Pan, kAudioUnitScope_Input, bus, savedPan, 0);
            
            //AudioUnitSetParameter(m_MixerUnit, kMultiChannelMixerParam_Pan, kAudioUnitScope_Input, bus, pan, 0);
        }
        
        // Volume de sortie du mixer
        AudioUnitSetParameter(m_MixerUnit, kMultiChannelMixerParam_Volume, kAudioUnitScope_Output, 0, 0.8f, 0);
        
        // Format stéréo sur les sorties EQ et Reverb
        CheckError(AudioUnitSetProperty(m_EQUnit,     kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &asbd, sizeof(asbd)), "Set EQ Output Format failed");
        CheckError(AudioUnitSetProperty(m_ReverbUnit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &asbd, sizeof(asbd)), "Set Reverb Output Format failed");
        
        // 6. Câblage : Mixer -> EQ -> Reverb -> Output
        CheckError(AUGraphConnectNodeInput(m_Graph, m_MixerNode,  0, m_EQNode,     0), "Connect Mixer→EQ failed");
        CheckError(AUGraphConnectNodeInput(m_Graph, m_EQNode,     0, m_ReverbNode, 0), "Connect EQ→Reverb failed");
        CheckError(AUGraphConnectNodeInput(m_Graph, m_ReverbNode, 0, m_OutputNode, 0), "Connect Reverb→Output failed");
        
        // 7. Initialisation
        CheckError(AUGraphInitialize(m_Graph), "AUGraphInitialize failed");
        
        // 8. Réglages post-init
        AudioUnitSetParameter(m_MixerUnit, kMultiChannelMixerParam_Volume, kAudioUnitScope_Output, 0, 1.0f, 0);
        
        Float32 randomValue = 80.0f;
        AudioUnitSetParameter(m_ReverbUnit, kReverb2Param_RandomizeReflections, kAudioUnitScope_Global, 0, randomValue, 0);
        
        // 9. Enregistrer le listener de changement de device
        AudioObjectPropertyAddress devAddr = {
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyElementMain
        };
        AudioObjectAddPropertyListener(kAudioObjectSystemObject, &devAddr,
                                       onDefaultDeviceChanged,
                                       (__bridge void *)(self));
    }
    
    return m_OutputUnit;
}

// ---------------------------------------------------------------------------
// Bascule vers un nouveau périphérique de sortie
// ---------------------------------------------------------------------------
- (void)setOutputDevice:(AudioDeviceID)deviceID
{
    if (!m_Graph || !m_OutputUnit) return;
    
    // — Vérifier que le device est vivant
    UInt32 isAlive = 0;
    UInt32 aliveSize = sizeof(UInt32);
    AudioObjectPropertyAddress aliveAddr = {
        kAudioDevicePropertyDeviceIsAlive,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    OSStatus err = AudioObjectGetPropertyData(deviceID, &aliveAddr, 0, NULL, &aliveSize, &isAlive);
    if (err != noErr || isAlive == 0) {
        NSLog(@"[Switch] Device %u non disponible, bascule annulée", deviceID);
        return;
    }
    
    // — Éviter un switch inutile
    AudioDeviceID currentDevice = kAudioObjectUnknown;
    UInt32 devSize = sizeof(AudioDeviceID);
    AudioUnitGetProperty(m_OutputUnit,
                         kAudioOutputUnitProperty_CurrentDevice,
                         kAudioUnitScope_Global, 0,
                         &currentDevice, &devSize);
    if (currentDevice == deviceID) return;
    
    // — Stopper et désinitialiser le graph ENTIER
    Boolean wasRunning = FALSE;
    AUGraphIsRunning(m_Graph, &wasRunning);
    if (wasRunning) AUGraphStop(m_Graph);
    AUGraphUninitialize(m_Graph);
    
    // — Changer le device sur l'OutputUnit
    err = AudioUnitSetProperty(m_OutputUnit,
                               kAudioOutputUnitProperty_CurrentDevice,
                               kAudioUnitScope_Global, 0,
                               &deviceID, sizeof(AudioDeviceID));
    if (err != noErr) {
        NSLog(@"[Switch] SetProperty échoué (%d), rollback sur device %u", (int)err, currentDevice);
        AudioUnitSetProperty(m_OutputUnit,
                             kAudioOutputUnitProperty_CurrentDevice,
                             kAudioUnitScope_Global, 0,
                             &currentDevice, sizeof(AudioDeviceID));
        AUGraphInitialize(m_Graph);
        if (wasRunning) AUGraphStart(m_Graph);
        return;
    }
    
    // — Réinitialiser le graph (rebranche toutes les connexions)
    err = AUGraphInitialize(m_Graph);
    if (err != noErr) {
        NSLog(@"[Switch] AUGraphInitialize échoué (%d)", (int)err);
        return;
    }
    
    // — Synchroniser le format à travers tout le graph
    //   Le nouveau device peut avoir une sample rate différente (ex: 44100 → 48000)
    AudioStreamBasicDescription deviceFormat;
    UInt32 asbdSize = sizeof(deviceFormat);
    AudioUnitGetProperty(m_OutputUnit,
                         kAudioUnitProperty_StreamFormat,
                         kAudioUnitScope_Output, 0,
                         &deviceFormat, &asbdSize);
    
    // Propager vers l'amont (sorties uniquement — les entrées du mixer restent mono)
    AudioUnitSetProperty(m_ReverbUnit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &deviceFormat, sizeof(deviceFormat));
    AudioUnitSetProperty(m_EQUnit,     kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &deviceFormat, sizeof(deviceFormat));
    AudioUnitSetProperty(m_MixerUnit,  kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &deviceFormat, sizeof(deviceFormat));
    
    // — Redémarrer si nécessaire
    if (wasRunning) {
        err = AUGraphStart(m_Graph);
        if (err != noErr)
            NSLog(@"[Switch] AUGraphStart échoué (%d)", (int)err);
        else
            NSLog(@"[Switch] Bascule réussie → device %u @ %.0f Hz", deviceID, deviceFormat.mSampleRate);
    }
}

// ---------------------------------------------------------------------------
- (void)setEqualizerGain:(id)gain forSliderIndex:(int)index
{
    AudioUnitSetParameter(m_EQUnit, (AudioUnitParameterID)index,
                          kAudioUnitScope_Global, 0, [gain floatValue], 0);
}

- (void)setEQGain:(float)gain forBand:(UInt32)bandIndex
{
    AudioUnitSetParameter(m_EQUnit, (AudioUnitParameterID)bandIndex,
                          kAudioUnitScope_Global, 0, gain, 0);
}

- (void)volumeChange:(id)volume
{
    AudioUnitSetParameter(m_OutputUnit, kHALOutputParam_Volume,
                          kAudioUnitScope_Global, 0, [volume floatValue], 0);
}

- (void)setEqualizerEnabled:(id)status
{
    UInt32 bypass = [status intValue];
    AudioUnitSetProperty(m_EQUnit, kAudioUnitProperty_BypassEffect,
                         kAudioUnitScope_Global, 0, &bypass, sizeof(bypass));
}

- (void)setReverbWetness:(id)wetness
{
    Float32 wetLevel = [wetness floatValue];
    CheckError(AudioUnitSetParameter(m_ReverbUnit,
                                     kReverb2Param_DryWetMix,
                                     kAudioUnitScope_Global, 0,
                                     wetLevel, 0),
               "Set Reverb Wet Level failed");
}

// ---------------------------------------------------------------------------
- (void)start
{
    if (m_Graph && ![self isRunning])
        CheckError(AUGraphStart(m_Graph), "AUGraphStart failed");
}

- (void)stop
{
    if (m_Graph && [self isRunning])
        CheckError(AUGraphStop(m_Graph), "AUGraphStop failed");
}

- (id)delegate       { return m_Delegate; }
/*
 - (void)setDelegate:(id)delegate { m_Delegate = delegate; }
 */

- (void)setDelegate:(id)delegate {
    m_Delegate = delegate;
    m_DelegateIMP = (void(*)(id, SEL, CAOutputUnit*, UInt32, UInt32, AudioBufferList*, AudioUnitRenderActionFlags*, const AudioTimeStamp*))
    [delegate methodForSelector:@selector(outputUnit:requestFrames:busNumber:data:flags:timeStamp:)];
}

- (BOOL)isRunning
{
    Boolean isRunning = FALSE;
    if (m_Graph)
        AUGraphIsRunning(m_Graph, &isRunning);
    return (BOOL)isRunning;
}

- (AudioStreamBasicDescription)deviceFormat
{
    AudioStreamBasicDescription fmt;
    UInt32 size = sizeof(fmt);
    AudioUnitGetProperty([self outputUnit],
                         kAudioUnitProperty_StreamFormat,
                         kAudioUnitScope_Output, 0,
                         &fmt, &size);
    return fmt;
}

- (AudioStreamBasicDescription)desiredFormat
{
    AudioStreamBasicDescription fmt;
    UInt32 size = sizeof(fmt);
    AudioUnitGetProperty([self outputUnit],
                         kAudioUnitProperty_StreamFormat,
                         kAudioUnitScope_Input, 0,
                         &fmt, &size);
    return fmt;
}

- (ComponentResult)setDesiredFormat:(AudioStreamBasicDescription)desiredFormat
{
    return AudioUnitSetProperty([self outputUnit],
                                kAudioUnitProperty_StreamFormat,
                                kAudioUnitScope_Input, 0,
                                &desiredFormat,
                                sizeof(AudioStreamBasicDescription));
}


- (void)setBusVolume:(id)sender
{
    NSSlider *s = (NSSlider *)sender;
    
    UInt32 bus = (UInt32)[s tag];
    
    // 1. Sauvegarde immédiate du réglage
    
    if(bus < 200 && bus >= 100) // C'est bien le groupe des PANORAMIQUES
    {
        UInt32 channelIndex = (UInt32)(bus - 100);
        float panValue = [s floatValue] - 1.0f; // On s'assure que c'est un float
        
        // 1. Appliquer au mixer immédiatement
        AudioUnitSetParameter(m_MixerUnit,
                              kMultiChannelMixerParam_Pan,
                              kAudioUnitScope_Input,
                              channelIndex,
                              panValue,
                              0);
        
        // 2. Sauvegarder proprement en float
        NSString *key = [NSString stringWithFormat:@"pan-%u", (unsigned int)channelIndex];
        [[NSUserDefaults standardUserDefaults] setDouble:panValue forKey:key];
        
        // Note: Pas besoin de synchronize en temps normal,
        // mais utile si tu vas vérifier le fichier .plist dans la seconde.
    }
    if(bus == 200) // PSG Volume Slider
    {
        float volume = [s floatValue];
        for(int i = 0 ; i<4; i++)
        {
            AudioUnitSetParameter(m_MixerUnit, kMultiChannelMixerParam_Volume, kAudioUnitScope_Input, i, volume, 0);
        }
    }
    if(bus == 201) // SCC Volume Slider
    {
        for(int i = 0 ; i<5; i++)
        {
            float volume = [s floatValue];
            AudioUnitSetParameter(m_MixerUnit, kMultiChannelMixerParam_Volume, kAudioUnitScope_Input, i+4, volume, 0);
        }
    }
    if(bus == 202) // SCC Volume Slider
    {
        for(int i = 0 ; i<15; i++)
        {
            float volume = [s floatValue];
            AudioUnitSetParameter(m_MixerUnit, kMultiChannelMixerParam_Volume, kAudioUnitScope_Input, i+9, volume, 0);
        }
    }
    if(bus == 203) // SCC Volume Slider
    {
        for(int i = 0 ; i<15; i++)
        {
            float volume = [s floatValue];
            AudioUnitSetParameter(m_MixerUnit, kMultiChannelMixerParam_Volume, kAudioUnitScope_Input, i+24, volume, 0);
        }
    }
    if(bus == 204) // SCC Volume Slider
    {
        for(int i = 0 ; i<2; i++)
        {
            float volume = [s floatValue];
            AudioUnitSetParameter(m_MixerUnit, kMultiChannelMixerParam_Volume, kAudioUnitScope_Input, i+39, volume, 0);
        }
    }
    
    if(bus < 300 && bus >= 200) // Volume Sliders
    {
        float volume = [s floatValue];
        AudioUnitSetParameter(m_MixerUnit, kMultiChannelMixerParam_Volume, kAudioUnitScope_Input, bus-200, volume, 0);
        NSString *key = [NSString stringWithFormat:@"vol-%u", (unsigned int)bus-200];
        [[NSUserDefaults standardUserDefaults] setFloat:volume forKey:key];
    }
}
@end
