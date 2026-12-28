//
//  m3uParser.m
//
//
//  Created by Valken on 16.11.09.
//  Copyright 2009 City-Hunter. All rights reserved.
//

#import "m3uParser.h"
#import "KSSArchive.h"

@implementation m3uParser

// Découpe aux virgules. "\," est une vraie virgule et "\\" une vraie barre, dans un titre par exemple.
- (NSMutableArray *)splitFields:(NSString *)line
{
    NSMutableArray *fields = [NSMutableArray array];
    NSMutableString *field = [NSMutableString string];
    NSUInteger length = [line length];
    
    for (NSUInteger i = 0; i < length; i++)
    {
        unichar c = [line characterAtIndex:i];
        unichar following = (i + 1 < length) ? [line characterAtIndex:i + 1] : 0;
        
        if (c == '\\' && (following == ',' || following == '\\'))
        {
            [field appendFormat:@"%C", following];
            i++;
        }
        else if (c == ',')
        {
            [fields addObject:field];
            field = [NSMutableString string];
        }
        else
        {
            [field appendFormat:@"%C", c];
        }
    }
    [fields addObject:field];
    return fields;
}

// Format d'une ligne : fichier::KSS,$piste,titre,durée,début de boucle,fondu
- (NSMutableArray *)parseM3uFile:(NSString *)fileLocation {
    NSArray *keys = [NSArray arrayWithObjects:@"fileActivated", @"fileLocation", @"fileType", @"trackNumber", @"trackTitle", @"trackDuration", @"trackLoopTime", @"trackFadeOut", nil];
    NSMutableArray *thePlayListArray = [[NSMutableArray alloc] init];
    
    myAudioToolBox = [[AUDIOToolbox alloc] init];
    
    // Fichier normal ou dans un zip : /Musique/Jeu.zip/Jeu.k3u
    NSString *m3uFile = [KSSArchive stringWithContentsOfFile:fileLocation];
    if (m3uFile == nil)
        NSLog(@"m3uParser : liste illisible : %@", fileLocation);
    
    // Les musiques sont à côté de la liste, donc dans le même zip si elle est dans un zip
    NSString *folder = [fileLocation stringByDeletingLastPathComponent];
    NSCharacterSet *blanks = [NSCharacterSet whitespaceCharacterSet];
    
    for (NSString *rawLine in [m3uFile componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]])
    {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:blanks];
        
        if ([line length] == 0 || [line characterAtIndex:0] == '#')
            continue;
        
        // Le nom du fichier s'arrête à "::", il peut donc contenir des virgules
        NSString *file;
        NSMutableArray *fields;
        NSRange separator = [line rangeOfString:@"::"];
        
        if (separator.location != NSNotFound)
        {
            file = [line substringToIndex:separator.location];
            fields = [self splitFields:[line substringFromIndex:NSMaxRange(separator)]];
        }
        else
        {
            fields = [self splitFields:line];
            file = [fields objectAtIndex:0];
            [fields removeObjectAtIndex:0];
        }
        if ([file length] == 0)
            continue;
        
        // fields : 0 type, 1 piste, 2 titre, 3 durée, 4 boucle, 5 fondu. Ce qui manque reste vide.
        while ([fields count] < 6)
            [fields addObject:@""];
        
        NSString *type = [fields objectAtIndex:0];
        NSString *track = [[fields objectAtIndex:1] stringByTrimmingCharactersInSet:blanks];
        NSString *title = [fields objectAtIndex:2];
        NSString *duration = [fields objectAtIndex:3];
        NSString *loopTime = [fields objectAtIndex:4];
        NSString *fadeOut = [fields objectAtIndex:5];
        
        // $1F : numéro de piste en hexadécimal
        if ([track hasPrefix:@"$"])
        {
            unsigned int number = 0;
            [[NSScanner scannerWithString:[track substringFromIndex:1]] scanHexInt:&number];
            track = [[NSNumber numberWithUnsignedInt:number] stringValue];
        }
        
        int seconds = [duration length] ? (int)[myAudioToolBox timeDecomp:duration] : 60;
        
        NSArray *values = [NSArray arrayWithObjects:
                           @"1", // pour activer ou non un morceau de la liste
                           [folder stringByAppendingPathComponent:file],
                           [type length] ? type : @"KSS",
                           [track length] ? track : @"0",
                           [title length] ? title : [[file lastPathComponent] stringByDeletingPathExtension],
                           [NSNumber numberWithInt:seconds],
                           [loopTime length] ? loopTime : @"0",
                           [fadeOut length] ? fadeOut : @"0",
                           nil];
        
        [thePlayListArray addObject:[NSMutableDictionary dictionaryWithObjects:values forKeys:keys]];
    } // End of parsing
    
    [myAudioToolBox release];
    myAudioToolBox = nil;
    
    return thePlayListArray;
}

@end
