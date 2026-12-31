#import <Cocoa/Cocoa.h>
#include <AudioUnit/AudioUnit.h>
#include <AudioToolbox/AudioToolbox.h>
#import "parametricEQ.h"
#import "effectChain.h"

@interface CAOutputUnit : NSObject {

    #define BUS_PSG_START 0   // 3 canaux
    #define BUS_SCC_START 3   // 5 canaux
    #define BUS_OPLL_START 8  // 9 ou 14 canaux (selon le mode Rhythm)
    #define BUS_DAC_START 22  // 1 canal
    
    AudioUnit m_OutputUnit;
    AudioUnit m_EQUnit;
    AUGraph   m_Graph;
    
    AUNode m_OutputNode;
    AudioUnit m_ReverbUnit;
    
    // L'égaliseur et la réverbération sont hors du graph : vstRack.m les range dans la chaîne d'effets
    CHAIN_UNIT *m_EQ, *m_Reverb;
    
    AUNode m_MixerNode;
    AudioUnit m_MixerUnit;
    
    
    id m_Delegate;
    void (*m_DelegateIMP)(id, SEL, CAOutputUnit*, UInt32, UInt32, AudioBufferList*, AudioUnitRenderActionFlags*, const AudioTimeStamp*);

}

- (void)start;
- (void)stop;
- (id)delegate;
- (void)setDelegate:(id)delegate;
- (AudioUnit)outputUnit;
- (BOOL)isRunning;
- (AudioStreamBasicDescription)deviceFormat;
- (AudioStreamBasicDescription)desiredFormat;
- (ComponentResult)setDesiredFormat:(AudioStreamBasicDescription)desiredFormat;
- (void)matchFormat;
- (void)volumeChange:(id)volume;
- (void)setEqualizerPoints:(const EqPoint *)points count:(int)count;
- (void)setEqualizerEnabled:(id)status;
- (void)setReverbWetness:(id)wetness;
- (void)setOutputDevice:(AudioDeviceID)deviceID;
- (void)setBusVolume:(id)sender;

@end

@interface NSObject(CAOutputUnitDelegate)
- (void)outputUnit:(CAOutputUnit *)outputUnit requestFrames:(UInt32)inNumberFrames busNumber:(UInt32)inBusNumber data:(AudioBufferList *)ioData flags:(AudioUnitRenderActionFlags *)ioActionFlags timeStamp:(const AudioTimeStamp *)inTimeStamp;

@end
