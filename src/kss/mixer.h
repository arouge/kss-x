//
//  mixer.h
//  KSS-X
//
//  Created by Valken on 03.04.2026.
//

#import <Cocoa/Cocoa.h>
#import "ChannelStripView.h"

@interface mixer : NSWindowController
{
    
}

@property (nonatomic, strong) id coordinator;
@property (nonatomic, weak) IBOutlet ChannelStripView *maTrancheAudio;
@property (strong) IBOutlet NSWindow *devicesMixer;

@end

