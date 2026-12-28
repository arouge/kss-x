//
//  m3uParser.h
//
//
//  Created by Valken on 16.11.09.
//  Copyright 2009 City-Hunter. All rights reserved.
//

#import <Cocoa/Cocoa.h>
#import "AUDIOToolbox.h"

@interface m3uParser : NSObject {
    AUDIOToolbox *myAudioToolBox;
}
    
- (NSMutableArray *)parseM3uFile:(NSString *)fileLocation;

// Fondu de fin d'un morceau, en secondes, à ajouter après sa durée. Le même pour l'écoute et les WAV.
+ (int)fadeOfTrack:(NSDictionary *)track duration:(int)seconds;

// Nom de fichier d'un morceau, sans extension : 08-Twilight. number est sa place dans la liste, à partir de 1.
+ (NSString *)nameOfTrack:(NSDictionary *)track number:(NSInteger)number of:(NSInteger)count;

@end
