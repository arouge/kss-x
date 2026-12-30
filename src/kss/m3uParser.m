//
//  m3uParser.m
//
//
//  Created by Valken on 16.11.09.
//  Copyright 2009 City-Hunter. All rights reserved.
//

#import "m3uParser.h"
#import "KSSArchive.h"
#include "vgm.h"

@implementation m3uParser

// Le fondu de la liste d'abord, même s'il est de 0. Sinon 5 secondes, l'usage pour ces listes,
// sauf pour un jingle : il se termine tout seul.
+ (int)fadeOfTrack:(NSDictionary *)track duration:(int)seconds
{
    id listed = [track objectForKey:@"trackFadeOut"];
    if (listed && [listed intValue] >= 0) return [listed intValue];
    return seconds >= 20 ? 5 : 0;
}

+ (NSString *)nameOfTrack:(NSDictionary *)track number:(NSInteger)number of:(NSInteger)count
{
    NSString *title = [[track objectForKey:@"trackTitle"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    
    // Un .kss ouvert sans liste : ses morceaux n'ont pas de titre, seulement leur numéro. Jeu-012
    if ([title length] == 0 || [title isEqualToString:@"No title specified"])
        return [NSString stringWithFormat:@"%@-%03d", [[[track objectForKey:@"fileLocation"] lastPathComponent] stringByDeletingPathExtension],
                [[track objectForKey:@"trackNumber"] intValue]];
    
    // "/" séparerait des dossiers et ":" est réservé
    title = [title stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
    title = [title stringByReplacingOccurrencesOfString:@":" withString:@"-"];
    if ([title length] > 80) title = [title substringToIndex:[title rangeOfComposedCharacterSequenceAtIndex:80].location];
    return [NSString stringWithFormat:@"%0*d-%@", count > 99 ? 3 : 2, (int)number, title];
}

+ (BOOL)isVgm:(NSString *)path
{
    NSString *extension = [[path pathExtension] lowercaseString];
    return [extension isEqualToString:@"vgm"] || [extension isEqualToString:@"vgz"];
}

- (void)dealloc
{
    [skipped release];
    [super dealloc];
}

- (NSArray *)skipped { return skipped; }

// title, seconds et fade : ce que dit la liste, nil, 0 et -1 si elle ne dit rien. Renvoie nil si KSS-X ne peut pas jouer ce morceau.
- (NSMutableDictionary *)vgmTrack:(NSString *)path title:(NSString *)title seconds:(int)seconds fade:(int)fade
{
    VGM_INFO info;
    if (!VGM_read_info([path UTF8String], &info))
    {
        NSLog(@"KSS-X : morceau laissé de côté : %@ (%s)", path, info.chip ? info.chip : "illisible");
        if (skipped == nil) skipped = [[NSMutableArray alloc] init];
        [skipped addObject:info.chip ? [NSString stringWithUTF8String:info.chip] : @""];
        return nil;
    }
    if ([title length] == 0) title = [NSString stringWithUTF8String:info.title];
    if ([title length] == 0) title = [[path lastPathComponent] stringByDeletingPathExtension];
    // Un morceau qui tourne : deux tours, puis un fondu. Un jingle : jusqu'à sa fin, qui est la vraie.
    if (seconds <= 0) seconds = (int)MIN(ceil(info.seconds + info.loop), 24 * 3600);
    if (fade < 0) fade = info.loop > 0 ? 5 : 0;
    return [NSMutableDictionary dictionaryWithObjectsAndKeys:
            @"1", @"fileActivated", path, @"fileLocation", @"VGM", @"fileType", @"0", @"trackNumber", title, @"trackTitle",
            [NSNumber numberWithInt:seconds], @"trackDuration", @"0", @"trackLoopTime", [NSNumber numberWithInt:fade], @"trackFadeOut", nil];
}

- (NSMutableArray *)listOfVgm:(NSArray *)paths
{
    NSMutableArray *list = [NSMutableArray array];
    for (NSString *path in paths)
    {
        NSDictionary *track = [self vgmTrack:path title:nil seconds:0 fade:-1];
        if (track) [list addObject:track];
    }
    return list;
}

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
        else if ([m3uParser isVgm:line]) // un nom de fichier seul, avec ses virgules
        {
            file = line;
            fields = [NSMutableArray array];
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
        
        // Fondu : en secondes ou en h:mm:ss. -1 si la liste ne dit rien, à ne pas confondre avec 0, "pas de fondu"
        fadeOut = [fadeOut stringByTrimmingCharactersInSet:blanks];
        int fade = [fadeOut length] ? MAX(0, (int)[myAudioToolBox timeDecomp:fadeOut]) : -1;
        
        // $1F : numéro de piste en hexadécimal
        if ([track hasPrefix:@"$"])
        {
            unsigned int number = 0;
            [[NSScanner scannerWithString:[track substringFromIndex:1]] scanHexInt:&number];
            track = [[NSNumber numberWithUnsignedInt:number] stringValue];
        }
        
        if ([m3uParser isVgm:file])
        {
            NSDictionary *vgm = [self vgmTrack:[folder stringByAppendingPathComponent:file] title:title
                                       seconds:([duration length] ? (int)[myAudioToolBox timeDecomp:duration] : 0) fade:fade];
            if (vgm) [thePlayListArray addObject:vgm];
            continue;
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
                           [NSNumber numberWithInt:fade],
                           nil];
        
        [thePlayListArray addObject:[NSMutableDictionary dictionaryWithObjects:values forKeys:keys]];
    } // End of parsing
    
    [myAudioToolBox release];
    myAudioToolBox = nil;
    
    return thePlayListArray;
}

@end
