#import "midiNames.h"

enum { kMostSounds = 20000, kMostBytes = 8 << 20 };

static NSString *trim(NSString *text) { return [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]; }

static void addSound(NSMutableArray *sounds, int program, int bank, NSString *name, NSString *group)
{
    name = trim(name);
    if (program < 1 || program > 128 || bank < -1 || bank > 16383 || ![name length] || [sounds count] >= kMostSounds) return;
    if ([name length] > 60) name = [name substringToIndex:60];
    [sounds addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:program], @"program",
                       [NSNumber numberWithInt:bank], @"bank", name, @"name", [group length] ? group : nil, @"group", nil]];
}

// Le même son ne vient qu'une fois : le premier trouvé
static NSArray *withoutDoubles(NSArray *sounds)
{
    NSMutableSet *seen = [NSMutableSet set];
    NSMutableArray *kept = [NSMutableArray array];
    for (NSDictionary *one in sounds)
    {
        NSNumber *key = [NSNumber numberWithInt:([[one objectForKey:@"bank"] intValue] + 1) * 129 + [[one objectForKey:@"program"] intValue]];
        if ([seen containsObject:key]) continue;
        [seen addObject:key];
        [kept addObject:one];
    }
    return kept;
}

static NSDictionary *table(NSString *name, NSArray *sounds)
{
    return [NSDictionary dictionaryWithObjectsAndKeys:name, @"name", withoutDoubles(sounds), @"sounds", nil];
}

static NSArray *linesOf(NSData *data)
{
    NSString *text = nil;
    const unsigned char *b = [data bytes];
    if ([data length] >= 2 && ((b[0] == 0xff && b[1] == 0xfe) || (b[0] == 0xfe && b[1] == 0xff)))
        text = [[[NSString alloc] initWithData:data encoding:NSUnicodeStringEncoding] autorelease];
    else if (memchr(b, 0, [data length])) return [NSArray array]; // ce n'est pas du texte
    if (!text) text = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    if (!text) text = [[[NSString alloc] initWithData:data encoding:NSWindowsCP1252StringEncoding] autorelease];
    if (!text) text = [[[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] autorelease];
    if ([text hasPrefix:@"\uFEFF"]) text = [text substringFromIndex:1];
    NSMutableArray *lines = [NSMutableArray array];
    for (NSString *line in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]])
        if ([(line = trim(line)) length]) [lines addObject:line];
    return lines;
}

// [Nom] : renvoie Nom
static NSString *titleIn(NSString *line)
{
    return [line length] > 2 && [line hasPrefix:@"["] && [line hasSuffix:@"]"] ? trim([line substringWithRange:NSMakeRange(1, [line length] - 2)]) : nil;
}

#pragma mark .txt

static NSArray *readText(NSData *data, NSString *name)
{
    NSMutableArray *sounds = [NSMutableArray array], *numbers = [NSMutableArray array], *names = [NSMutableArray array], *groups = [NSMutableArray array];
    NSCharacterSet *between = [NSCharacterSet characterSetWithCharactersInString:@" \t=.,;:-)"];
    NSString *group = @"";
    BOOL zero = NO, numbered = NO;
    for (NSString *line in linesOf(data))
    {
        if ([line hasPrefix:@"#"] || [line hasPrefix:@";"]) continue;
        NSString *title = titleIn(line);
        if (title) { group = title; continue; }
        NSScanner *scan = [NSScanner scannerWithString:line];
        int number = -1;
        // « 3rd Wave » n'est pas le son 3
        if (![[NSCharacterSet decimalDigitCharacterSet] characterIsMember:[line characterAtIndex:0]] || ![scan scanInt:&number]
            || [scan scanLocation] >= [line length] || ![between characterIsMember:[line characterAtIndex:[scan scanLocation]]]) number = -1;
        if (number >= 0)
        {
            line = [[line substringFromIndex:[scan scanLocation]] stringByTrimmingCharactersInSet:between];
            numbered = YES;
            if (number == 0) zero = YES;
        }
        if (![line length]) continue;
        [numbers addObject:[NSNumber numberWithInt:number]];
        [names addObject:line];
        [groups addObject:group];
        if ([names count] >= kMostSounds) break;
    }
    // Un fichier quelconque n'est pas une table : sans numéros, il ne doit pas dépasser 128 lignes
    if (!numbered && [names count] > 128) return [NSArray array];
    for (NSUInteger i = 0; i < [names count]; i++)
    {
        int number = [[numbers objectAtIndex:i] intValue];
        if (numbered && number < 0) continue;
        addSound(sounds, numbered ? number + zero : (int)i + 1, -1, [names objectAtIndex:i], [groups objectAtIndex:i]);
    }
    return [sounds count] ? [NSArray arrayWithObject:table(name, sounds)] : [NSArray array];
}

#pragma mark .ins

// La banque d'un « Patch[...] », selon la façon dont l'appareil la reçoit
static int bankFrom(int value, int method)
{
    if (value < 0 || value > 16383 || method == 3) return -1;
    if (method == 1) return (value & 127) << 7;
    if (method == 2) return value & 127;
    return value;
}

static NSArray *readIns(NSData *data)
{
    NSMutableDictionary *lists = [NSMutableDictionary dictionary]; // les noms : numéro -> nom
    NSMutableDictionary *parents = [NSMutableDictionary dictionary];
    NSMutableArray *instruments = [NSMutableArray array];
    NSMutableDictionary *current = nil;
    NSString *title = nil;
    int part = 0; // 1 : les noms, 2 : les appareils
    for (NSString *line in linesOf(data))
    {
        if ([line hasPrefix:@";"]) continue;
        if ([line hasPrefix:@"."])
        {
            NSString *low = [line lowercaseString];
            part = [low hasPrefix:@".patch names"] ? 1 : [low hasPrefix:@".instrument definitions"] ? 2 : 0;
            current = nil;
            continue;
        }
        if (!part) continue;
        NSRange equal = [line rangeOfString:@"="];
        NSString *found = equal.length ? nil : titleIn(line);
        if (found)
        {
            title = found;
            current = [NSMutableDictionary dictionary];
            if (part == 1) [lists setObject:current forKey:title];
            else
            {
                [current setObject:title forKey:@"name"];
                [current setObject:[NSMutableArray array] forKey:@"banks"];
                [instruments addObject:current];
            }
            continue;
        }
        if (!current || !equal.length) continue;
        NSString *key = trim([line substringToIndex:equal.location]), *value = trim([line substringFromIndex:NSMaxRange(equal)]);
        NSString *low = [key lowercaseString];
        if (part == 1)
        {
            if ([low isEqualToString:@"basedon"]) [parents setObject:value forKey:title];
            else if ([[NSCharacterSet decimalDigitCharacterSet] characterIsMember:[key length] ? [key characterAtIndex:0] : ' '])
                [current setObject:value forKey:[NSNumber numberWithInt:[key intValue]]];
        }
        else if ([low isEqualToString:@"bankselmethod"]) [current setObject:[NSNumber numberWithInt:[value intValue]] forKey:@"method"];
        else if ([low hasPrefix:@"patch["] && [low hasSuffix:@"]"])
        {
            NSString *which = trim([key substringWithRange:NSMakeRange(6, [key length] - 7)]);
            [[current objectForKey:@"banks"] addObject:[NSArray arrayWithObjects:
                [NSNumber numberWithInt:[which isEqualToString:@"*"] ? -1 : [which intValue]], value, nil]];
        }
    }
    
    // Une liste peut en compléter une autre
    NSMutableDictionary *whole = [NSMutableDictionary dictionary];
    for (NSString *name in lists)
    {
        NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:[lists objectForKey:name]];
        NSString *parent = [parents objectForKey:name];
        for (int i = 0; parent && i < 8; i++, parent = [parents objectForKey:parent])
            for (NSNumber *number in [lists objectForKey:parent])
                if (![all objectForKey:number]) [all setObject:[[lists objectForKey:parent] objectForKey:number] forKey:number];
        [whole setObject:all forKey:name];
    }
    
    NSMutableArray *tables = [NSMutableArray array];
    for (NSDictionary *instrument in instruments)
    {
        NSMutableArray *sounds = [NSMutableArray array];
        NSArray *banks = [instrument objectForKey:@"banks"];
        int method = [[instrument objectForKey:@"method"] intValue];
        for (NSArray *bank in banks)
        {
            NSString *name = [bank objectAtIndex:1];
            NSDictionary *list = [whole objectForKey:name];
            for (int i = 0; i < 128; i++)
            {
                NSString *sound = [list objectForKey:[NSNumber numberWithInt:i]];
                if (sound) addSound(sounds, i + 1, bankFrom([[bank objectAtIndex:0] intValue], method), sound, [banks count] > 1 ? name : nil);
            }
        }
        if ([sounds count]) [tables addObject:table([instrument objectForKey:@"name"], sounds)];
    }
    if ([tables count]) return tables;
    
    // Des noms sans appareil : une table par liste
    for (NSString *name in [[whole allKeys] sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)])
    {
        NSMutableArray *sounds = [NSMutableArray array];
        for (int i = 0; i < 128; i++)
        {
            NSString *sound = [[whole objectForKey:name] objectForKey:[NSNumber numberWithInt:i]];
            if (sound) addSound(sounds, i + 1, -1, sound, nil);
        }
        if ([sounds count]) [tables addObject:table(name, sounds)];
    }
    return tables;
}

#pragma mark .midnam

@interface midnamReader : NSObject <NSXMLParserDelegate>
{
@public
    NSMutableDictionary *lists;  // nom -> sons
    NSMutableArray *banks;       // dans l'ordre du fichier
    NSMutableDictionary *bank;   // celle qu'on lit
    NSMutableArray *list;
    NSMutableDictionary *patch;
    NSMutableString *text;
    NSString *model;
}
@end

@implementation midnamReader

- (id)init
{
    if ((self = [super init]))
    {
        lists = [[NSMutableDictionary alloc] init];
        banks = [[NSMutableArray alloc] init];
    }
    return self;
}

- (void)dealloc
{
    [lists release]; [banks release]; [bank release]; [patch release]; [text release]; [model release];
    [super dealloc];
}

- (void)parser:(NSXMLParser *)parser didStartElement:(NSString *)element namespaceURI:(NSString *)uri qualifiedName:(NSString *)full attributes:(NSDictionary *)about
{
    NSString *name = [about objectForKey:@"Name"];
    if ([element isEqualToString:@"PatchBank"])
    {
        [bank release];
        bank = [[NSMutableDictionary alloc] init];
        if (name) [bank setObject:name forKey:@"name"];
        [banks addObject:bank];
    }
    else if ([element isEqualToString:@"PatchNameList"])
    {
        // Une liste sans nom n'est connue que de sa banque
        if (![name length] || [lists objectForKey:name]) name = [NSString stringWithFormat:@"%@\n%d", name ? name : @"", (int)[lists count]];
        list = [NSMutableArray array];
        [lists setObject:list forKey:name];
        if (bank) [bank setObject:name forKey:@"list"];
    }
    else if ([element isEqualToString:@"UsesPatchNameList"])
    {
        if (bank && name) [bank setObject:name forKey:@"list"];
    }
    else if ([element isEqualToString:@"Patch"])
    {
        [patch release];
        patch = [[NSMutableDictionary alloc] init];
        if (name) [patch setObject:name forKey:@"name"];
        if ([about objectForKey:@"ProgramChange"]) [patch setObject:[about objectForKey:@"ProgramChange"] forKey:@"program"];
        else if ([about objectForKey:@"Number"]) [patch setObject:[about objectForKey:@"Number"] forKey:@"number"];
    }
    else if ([element isEqualToString:@"ProgramChange"])
    {
        if (patch && [about objectForKey:@"Number"]) [patch setObject:[about objectForKey:@"Number"] forKey:@"program"];
    }
    else if ([element isEqualToString:@"ControlChange"])
    {
        int control = [[about objectForKey:@"Control"] intValue];
        if ((control == 0 || control == 32) && [about objectForKey:@"Value"])
            [(patch ? patch : bank) setObject:[about objectForKey:@"Value"] forKey:control ? @"lsb" : @"msb"];
    }
    else if ([element isEqualToString:@"Model"] && !model) text = [[NSMutableString alloc] init];
}

- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)more { [text appendString:more]; }

- (void)parser:(NSXMLParser *)parser didEndElement:(NSString *)element namespaceURI:(NSString *)uri qualifiedName:(NSString *)full
{
    if ([element isEqualToString:@"Patch"])
    {
        if (patch && list && [list count] < kMostSounds) [list addObject:patch];
        [patch release];
        patch = nil;
    }
    else if ([element isEqualToString:@"PatchNameList"]) list = nil;
    else if ([element isEqualToString:@"PatchBank"]) { [bank release]; bank = nil; }
    else if ([element isEqualToString:@"Model"] && text)
    {
        if ([trim(text) length]) model = [trim(text) copy];
        [text release];
        text = nil;
    }
}

// La banque écrite dans un son, ou dans la banque qui le contient
static int bankOfEntry(NSDictionary *one)
{
    NSString *msb = [one objectForKey:@"msb"], *lsb = [one objectForKey:@"lsb"];
    return msb || lsb ? ([msb intValue] & 127) << 7 | ([lsb intValue] & 127) : -1;
}

- (NSArray *)sounds
{
    NSMutableArray *sounds = [NSMutableArray array], *from = [NSMutableArray arrayWithArray:banks];
    if (![from count])
        for (NSString *name in [[lists allKeys] sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)])
            [from addObject:[NSDictionary dictionaryWithObjectsAndKeys:name, @"list", [lists count] > 1 ? name : nil, @"name", nil]];
    for (NSDictionary *one in from)
    {
        int place = 0;
        for (NSDictionary *sound in [lists objectForKey:[one objectForKey:@"list"]])
        {
            NSString *program = [sound objectForKey:@"program"];
            int own = bankOfEntry(sound);
            if ([sound objectForKey:@"name"])
                addSound(sounds, (program ? [program intValue] : place) + 1, own >= 0 ? own : bankOfEntry(one), [sound objectForKey:@"name"],
                         [from count] > 1 ? [one objectForKey:@"name"] : nil);
            place++;
        }
        if ([sounds count] >= kMostSounds) break;
    }
    return sounds;
}

@end

static NSArray *readMidnam(NSData *data, NSString *name)
{
    midnamReader *reader = [[[midnamReader alloc] init] autorelease];
    NSXMLParser *parser = [[[NSXMLParser alloc] initWithData:data] autorelease];
    [parser setShouldResolveExternalEntities:NO];
    [parser setDelegate:reader];
    [parser parse];
    NSArray *sounds = [reader sounds]; // un fichier abîmé donne ce qui a pu être lu
    return [sounds count] ? [NSArray arrayWithObject:table(reader->model ? reader->model : name, sounds)] : [NSArray array];
}

#pragma mark -

static NSString *folder(void)
{
    return [[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) objectAtIndex:0]
            stringByAppendingPathComponent:@"KSS-X/Instruments"];
}

static NSString *fileOf(NSString *name) { return [[folder() stringByAppendingPathComponent:name] stringByAppendingPathExtension:@"plist"]; }

// Le nom devient celui d'un fichier
static NSString *cleanName(NSString *name)
{
    name = trim([[name componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/:\\\n\r\t"]] componentsJoinedByString:@" "]);
    while ([name hasPrefix:@"."]) name = [name substringFromIndex:1];
    if ([name length] > 60) name = trim([name substringToIndex:60]);
    return [name length] ? name : @"Instrument";
}

static NSMutableDictionary *opened; // celles qu'on a déjà lues
static NSMutableDictionary *likes;  // et leurs sons qui ressemblent à ceux de l'OPLL

// Ce qu'on cherche pour chaque instrument de l'OPLL, du plus juste au moins bon
static NSString * const kLike[15] = {
    @"violin,vln,fiddle,strings,str sect,str,viola",
    @"nylon guitar,acoustic guitar,steel guitar,guitar,nylon,gtr,gt",
    @"acoustic grand,grand piano,acou piano,piano,pno",
    @"flute,flt,recorder,piccolo,ocarina,pan pipe",
    @"clarinet,clar,oboe,woodwind",
    @"oboe,engl horn,english horn,bassoon,clarinet",
    @"trumpet,trpt,tpt,trp,brass,brs",
    @"church org,pipe org,organ,org",
    @"french horn,fr horn,f horn,frhorn,horn,trombone,brass,brs",
    @"sawtooth,saw lead,saw,synth lead,syn lead,square,lead,synth,syn brass,poly",
    @"harpsi,hpschd,clavi,clav",
    @"vibraphone,vibe,vib,marimba,glock",
    @"synth bass,syn bass,synbass,synthbass,bass",
    @"acoustic bass,acoustic bs,acou bass,ac bass,upright,wood bass,fingered,elec bass,contrabass,bass",
    @"clean guitar,clean gt,elec gtr,elec guitar,electric guitar,e gtr,jazz gt,jazz guitar,overdrive,distortion,dist gt,guitar,gtr,gt",
};

// Les lettres et les chiffres, un espace entre les mots
static NSString *wordsOf(NSString *name)
{
    NSMutableString *words = [NSMutableString string];
    for (NSString *word in [[name lowercaseString] componentsSeparatedByCharactersInSet:[[NSCharacterSet alphanumericCharacterSet] invertedSet]])
        if ([word length]) [words appendFormat:@"%@%@", [words length] ? @" " : @"", word];
    return words;
}

// 3 : le nom tout entier, un petit numéro mis à part (« Oboe 1 », mais pas « Oboe 2001 »). 2 : il commence un mot
static int likeness(NSString *words, NSString *key)
{
    NSRange found = [words rangeOfString:key];
    if (!found.length) return 0;
    if (found.location == 0)
    {
        NSString *rest = trim([words substringFromIndex:[key length]]);
        if ([rest length] < 3 && ![[rest stringByTrimmingCharactersInSet:[NSCharacterSet decimalDigitCharacterSet]] length]) return 3;
        return 2;
    }
    return [words rangeOfString:[@" " stringByAppendingString:key]].length ? 2 : 0;
}

static NSArray *likesIn(NSArray *sounds)
{
    NSMutableArray *names = [NSMutableArray array], *found = [NSMutableArray array];
    for (NSDictionary *one in sounds) [names addObject:wordsOf([one objectForKey:@"name"])];
    for (int i = 0; i < 15; i++)
    {
        id best = [NSNull null];
        int most = 0;
        for (NSString *key in [kLike[i] componentsSeparatedByString:@","])
        {
            for (NSUInteger n = 0; n < [names count] && most < 3; n++)
            {
                int like = likeness([names objectAtIndex:n], key);
                if (like > most) { most = like; best = [sounds objectAtIndex:n]; }
            }
            if (most) break;
        }
        [found addObject:best];
    }
    return found;
}

@implementation midiNames

+ (NSArray *)fileTypes { return [NSArray arrayWithObjects:@"midnam", @"ins", @"txt", nil]; }

+ (NSArray *)tablesInFile:(NSString *)path
{
    NSDictionary *about = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
    if (!about || [about fileSize] > kMostBytes) return [NSArray array];
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (![data length]) return [NSArray array];
    NSString *name = [[path lastPathComponent] stringByDeletingPathExtension], *type = [[path pathExtension] lowercaseString];
    if ([type isEqualToString:@"midnam"]) return readMidnam(data, name);
    if ([type isEqualToString:@"ins"]) return readIns(data);
    return readText(data, name);
}

+ (NSArray *)names
{
    NSMutableArray *names = [NSMutableArray array];
    for (NSString *file in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:folder() error:NULL])
        if ([[file pathExtension] isEqualToString:@"plist"]) [names addObject:[file stringByDeletingPathExtension]];
    return [names sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)];
}

+ (NSArray *)check:(id)sounds
{
    NSMutableArray *good = [NSMutableArray array];
    if (![sounds isKindOfClass:[NSArray class]]) return good;
    for (id one in sounds)
    {
        if (![one isKindOfClass:[NSDictionary class]]) continue;
        id program = [one objectForKey:@"program"], bank = [one objectForKey:@"bank"], name = [one objectForKey:@"name"], group = [one objectForKey:@"group"];
        if (![program isKindOfClass:[NSNumber class]] || ![bank isKindOfClass:[NSNumber class]] || ![name isKindOfClass:[NSString class]]) continue;
        addSound(good, [program intValue], [bank intValue], name, [group isKindOfClass:[NSString class]] ? group : nil);
    }
    return withoutDoubles(good);
}

+ (NSArray *)soundsOf:(NSString *)name
{
    if (![name length] || ![cleanName(name) isEqualToString:name]) return nil;
    NSArray *sounds = [opened objectForKey:name];
    if (!sounds)
    {
        sounds = [self check:[NSArray arrayWithContentsOfFile:fileOf(name)]];
        if (!opened) opened = [[NSMutableDictionary alloc] init];
        [opened setObject:sounds forKey:name]; // même vide : on ne relit pas le disque à chaque image
    }
    return [sounds count] ? sounds : nil;
}

+ (NSDictionary *)soundLike:(int)instrument in:(NSString *)name
{
    NSArray *sounds = [self soundsOf:name];
    if (!sounds || instrument < 1 || instrument > 15) return nil;
    if (![likes objectForKey:name])
    {
        if (!likes) likes = [[NSMutableDictionary alloc] init];
        [likes setObject:likesIn(sounds) forKey:name];
    }
    id one = [[likes objectForKey:name] objectAtIndex:instrument - 1];
    return one == [NSNull null] ? nil : one;
}

+ (NSString *)keep:(NSArray *)sounds as:(NSString *)name
{
    name = cleanName(name);
    sounds = [self check:sounds];
    if (![sounds count]) return nil;
    [[NSFileManager defaultManager] createDirectoryAtPath:folder() withIntermediateDirectories:YES attributes:nil error:NULL];
    if (![sounds writeToFile:fileOf(name) atomically:YES]) return nil;
    [opened removeObjectForKey:name];
    [likes removeObjectForKey:name];
    return name;
}

+ (void)forget:(NSString *)name
{
    if (![cleanName(name) isEqualToString:name]) return;
    [[NSFileManager defaultManager] removeItemAtPath:fileOf(name) error:NULL];
    [opened removeObjectForKey:name];
    [likes removeObjectForKey:name];
}

@end
