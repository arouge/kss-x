#import "mainMenu.h"
#import "aboutWindow.h"
#import "kssPlayer.h"
#import "preferencesController.h"
#import "exportwave.h"
#import "equalizer.h"
#import "mixingDesk.h"
#import "studioMode.h"
#import "patchBay.h"
#import "vstRack.h"
#import "trackerWindow.h"
#import "waveDrag.h"
#import "soundSpectrum.h"
#import "darkAlert.h"
#import "localized.h"

@implementation mainMenu

- (IBAction)miniPlayerOpenKSS:(id)sender
{
    [_playerController openFile];
}

- (void)awakeFromNib
{
    translateMenus();
    [NSApp setDelegate:(id)self]; // pour recevoir les fichiers du Finder et du Dock : application:openFiles:
    
    defaults = [NSUserDefaults standardUserDefaults];
    
    // ... tes lectures existantes (VDP, PlayTime, Masks) ...
    NSInteger prefVdpSpeed = [defaults integerForKey:vdpSpeedKey];
    defaultPlayTime = [defaults integerForKey:playTimeKey];
    NSInteger prefPsgMask = [defaults integerForKey:@"psgMask"];
    NSInteger prefSccMask = [defaults integerForKey:@"sccMask"];
    NSInteger prefOplMask = [defaults integerForKey:@"oplMask"];
    NSInteger prefOpllMask = [defaults integerForKey:@"opllMask"];
    
    [NSWindow setAllowsAutomaticWindowTabbing:NO];
    
    // 1. Initialisation par défaut si nécessaire
    if (!prefVdpSpeed) prefVdpSpeed = 0;
    [defaults setInteger:prefVdpSpeed forKey:vdpSpeedKey];
    
    if (!defaultPlayTime) defaultPlayTime = 90;
    [defaults setInteger:defaultPlayTime forKey:playTimeKey];
    
    // 2. Création de l'objet KSS et Audio
    myKSS = [[kssObject alloc] initWithCoordinator:self];
    [myKSS createAudio];
    
    [mixingDesk installWithEngine:myKSS];
    [patchBay installWithEngine:myKSS];
    [vstRack installWithEngine:myKSS];
    [trackerWindow installWithEngine:myKSS];
    [studioMode install];
    [waveDrag installWithEngine:myKSS];
    [soundSpectrum installWithEngine:myKSS];
    
    // 3. Configuration du moteur
    [myKSS setSongNumber:0];
    [myKSS setVdpSpeed:prefVdpSpeed];
   [myKSS setBufferSize:4096]; // Ton réglage parfait !
    
    [myKSS setPsgMask:prefPsgMask];
    [myKSS setSccMask:prefSccMask];
    [myKSS setOplMask:prefOplMask];
    [myKSS setOpllMask:prefOpllMask];
    
    
    [myKSS pause];
    [self displayPlayer:self];
    
    _equalizer = [[equalizer alloc] initWithWindowNibName:@"equalizer" coordinator:self];
    [_equalizer window];
    dispatch_async(dispatch_get_main_queue(), ^{ [self reopenWindows]; }); // après le lecteur
    
    
    id consentStatus = [[NSUserDefaults standardUserDefaults] objectForKey:@"AllowAutoUpdate"];

        if (consentStatus == nil) {
            [self promptForUpdateConsent];
        }
        
        if ([[NSUserDefaults standardUserDefaults] boolForKey:@"AllowAutoUpdate"]) {
            NSURL *urlMan = [NSURL URLWithString:[NSString stringWithFormat:@"https://www.city-hunter.org/kss-x/update.json"]];
            NSURLRequest *request = [NSURLRequest requestWithURL:urlMan
                                                     cachePolicy:NSURLRequestReloadIgnoringLocalAndRemoteCacheData
                                                 timeoutInterval:10.0];
            
            [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                // 1. Si erreur ou pas de données, on sort en silence (mode auto)
                if (!data || error) return;

                // 2. Parsing du JSON
                NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                if (!json) return;

                NSString *vServer = [json[@"version"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                NSString *vLocal = [[[[NSBundle mainBundle] infoDictionary] objectForKey:@"CFBundleVersion"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                
                // 3. Si une mise à jour est trouvée
                if (vServer && [self compareVersion:vLocal withVersion:vServer] == NSOrderedAscending) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [self proposeUpdate:json];
                    });
                }
            }] resume];
        }
    
     
}

- (void)promptForUpdateConsent {
    NSInteger answer = [darkAlert runWithTitle:L(@"Automatic update check")
                                       message:L(@"Would you like KSS-X to look for a new version at launch? You can change this later in the Preferences.")
                                         notes:nil
                                       buttons:[NSArray arrayWithObjects:L(@"Allow"), L(@"Do not allow"), nil]];
    
    [[NSUserDefaults standardUserDefaults] setBool:(answer == 0) forKey:@"AllowAutoUpdate"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

#pragma mark Les fenêtres ouvertes la dernière fois

// macOS garde la place de chaque fenêtre ; il reste à savoir lesquelles étaient ouvertes. Le lecteur s'ouvre toujours.
- (void)reopenWindows
{
    NSArray *names = [defaults arrayForKey:@"openWindows"];
    [mixingDesk reopen:names];
    [patchBay reopen:names];
    [vstRack reopen:names];
    if ([names containsObject:@"effectsParametric"]) [_equalizer showWindow:self];
    [[_playerController window] makeKeyAndOrderFront:nil];
    
    // À partir d'ici seulement, pour ne pas effacer la liste avant de l'avoir lue
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(windowsChanged:) name:NSWindowDidBecomeKeyNotification object:nil];
    [center addObserver:self selector:@selector(windowsChanged:) name:NSWindowWillCloseNotification object:nil];
    [center addObserver:self selector:@selector(rememberWindows) name:NSApplicationWillTerminateNotification object:nil];
}

// Au tour suivant : pendant WillClose, la fenêtre est encore visible
- (void)windowsChanged:(NSNotification *)notification
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(rememberWindows) object:nil];
    [self performSelector:@selector(rememberWindows) withObject:nil afterDelay:0];
}

- (void)rememberWindows
{
    NSMutableArray *names = [NSMutableArray array];
    for (NSWindow *window in [NSApp windows])
        if (([window isVisible] || [window isMiniaturized]) && [[window frameAutosaveName] length]) [names addObject:[window frameAutosaveName]];
    [defaults setObject:names forKey:@"openWindows"];
}

#pragma mark -

// Nouvelle version : la même fenêtre au lancement et depuis le menu
- (void)proposeUpdate:(NSDictionary *)json
{
    NSString *vServer = [json[@"version"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    NSString *vLocal = [[[[NSBundle mainBundle] infoDictionary] objectForKey:@"CFBundleVersion"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    
    // Les nouveautés dans la langue de l'utilisateur si update.json les donne : « changelog_fr », « changelog_ja »...
    NSString *cLog = json[[@"changelog_" stringByAppendingString:shownLanguage()]];
    if (!cLog || [cLog length] == 0) cLog = json[@"changelog"];
    if (!cLog || [cLog length] == 0) {
        cLog = L(@"Minor improvements and bug fixes.");
    }
    
    NSInteger answer = [darkAlert runWithTitle:[NSString stringWithFormat:L(@"KSS-X %@ is available"), vServer]
                                       message:[NSString stringWithFormat:L(@"You have version %@. Here is what's new:"), vLocal]
                                         notes:cLog
                                       buttons:[NSArray arrayWithObjects:L(@"Download"), L(@"Later"), nil]];
    if (answer == 0) {
        NSString *downloadUrl = json[@"download_url"];
        if (downloadUrl) {
            [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:downloadUrl]];
        }
    }
}

- (IBAction)updateCheck:(id)sender {
    // --- MENU MANUEL ---
//    NSURL *urlMan = [NSURL URLWithString:[NSString stringWithFormat:@"https://www.city-hunter.org/kss-x/update.json?t=%.0f", [[NSDate date] timeIntervalSince1970]]];
    NSURL *urlMan = [NSURL URLWithString:[NSString stringWithFormat:@"https://www.city-hunter.org/kss-x/update.json"]];
    NSURLRequest *request = [NSURLRequest requestWithURL:urlMan
                                             cachePolicy:NSURLRequestReloadIgnoringLocalAndRemoteCacheData
                                         timeoutInterval:10.0];
    
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            
            // 1. Réseau absent, ou réponse illisible
            NSDictionary *json = data && !error ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            NSString *vServer = [json[@"version"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if (!vServer) {
                [darkAlert runWithTitle:L(@"Can't check for updates")
                                message:L(@"The KSS-X site could not be reached. Please try again later.")
                                  notes:nil
                                buttons:[NSArray arrayWithObject:L(@"OK")]];
                return;
            }
            
            // 2. Comparaison et affichage
            NSString *vLocal = [[[[NSBundle mainBundle] infoDictionary] objectForKey:@"CFBundleVersion"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if ([self compareVersion:vLocal withVersion:vServer] == NSOrderedAscending) {
                [self proposeUpdate:json];
            } else {
                [darkAlert runWithTitle:L(@"KSS-X is up to date")
                                message:[NSString stringWithFormat:L(@"You are already using the latest version (%@)."), vLocal]
                                  notes:nil
                                buttons:[NSArray arrayWithObject:L(@"OK")]];
            }
        });
    }] resume];
}

// Compare deux versions de type "1.2.3"
// Retourne NSOrderedAscending si v1 < v2, NSOrderedSame si v1 == v2, NSOrderedDescending si v1 > v2
- (NSComparisonResult)compareVersion:(NSString *)v1 withVersion:(NSString *)v2 {
    NSArray<NSString *> *c1 = [v1 componentsSeparatedByString:@"."];
    NSArray<NSString *> *c2 = [v2 componentsSeparatedByString:@"."];
    
    NSUInteger maxLen = MAX(c1.count, c2.count);
    
    for (NSUInteger i = 0; i < maxLen; i++) {
        NSInteger n1 = (i < c1.count) ? [c1[i] integerValue] : 0;
        NSInteger n2 = (i < c2.count) ? [c2[i] integerValue] : 0;
        
        if (n1 < n2) return NSOrderedAscending;
        if (n1 > n2) return NSOrderedDescending;
    }
    return NSOrderedSame;
}

- (NSInteger)defaultPlayTime
{
    return defaultPlayTime;
}

- (void)setDefaultPlayTime:(NSInteger)time
{
    defaultPlayTime = time;
    [defaults setInteger:defaultPlayTime forKey:playTimeKey];
}

- (IBAction)displayAboutBox:(id)sender
{
    dispatch_async(dispatch_get_main_queue(),^ {
    if (_aboutController == nil)
    {
        _aboutController = [[aboutWindow alloc] initWithWindowNibName:@"aboutController"];
    }
    [_aboutController showWindow:self];
    });
}

- (IBAction)displayPlayer:(id)sender
{
    dispatch_async(dispatch_get_main_queue(),^
    {
        if (_playerController == nil)
        {
            _playerController = [[kssPlayer alloc] initWithWindowNibName:@"kssPlayer" coordinator:self];
        }
        if([[_playerController window] isVisible])
        {
            [[_playerController window] close];
        }
        else
        {
            [_playerController showWindow:self];
        }
    });
}

- (IBAction)displayPreferencesWindow:(id)sender
{
    dispatch_async(dispatch_get_main_queue(),^ {
    if (_prefController == nil)
    {
       _prefController = [[preferencesController alloc] initWithWindowNibName:@"preferences" coordinator:self];
    }
    
    [_prefController showWindow:self];
    });
}


- (IBAction)displayExport:(id)sender
{
    dispatch_async(dispatch_get_main_queue(),^ {
    if (_exportwave == nil)
    {
        _exportwave = [[exportwave alloc] initWithWindowNibName:@"export"];
    }
    
    if([[_exportwave window] isVisible])
    {
        [[_exportwave window] close];
    }
    else
    {
        [_exportwave showWindow:self];
    }
    });
}

- (IBAction)displayEqualizer:(id)sender
{
    dispatch_async(dispatch_get_main_queue(),^ {
        if (_equalizer == nil)
        {
            _equalizer = [[equalizer alloc] initWithWindowNibName:@"equalizer" coordinator:self];
        }
    
        if([[_equalizer window] isVisible])
        {
            [[_equalizer window] close];
        }
        else
        {
            [_equalizer showWindow:self];
        }
    });
}

- (void)showEffects
{
    [_equalizer showWindow:self];
    [[_equalizer window] makeKeyAndOrderFront:nil];
}

- (void)toggleEqualizerBypass { [_equalizer toggleBypass]; }

- (void)setfile:(NSString *)fileName
{
    if (!fileName) return;
    if(![fileName isEqualToString:m_fileName])
        [myKSS setKssFile:fileName];

    m_fileName = [fileName copy];
    return;
}

- (void)setTrack:(NSInteger)trackNumber
{
    if([myKSS fileOpen])
    {
        [myKSS setSongNumber:(int)trackNumber];
        [myKSS play];
    }
}

// Durée et fondu de fin du morceau, en secondes. 0 et 0 : il tourne sans fin.
- (void)setSongTime:(NSInteger)seconds fadeOut:(NSInteger)fade
{
    [myKSS setSongTime:(int)seconds];
    [myKSS setFadeOutTime:(int)fade];
}

- (void)timeUpdated
{
    [_playerController timeUpdated];
}

-(void)setPsgMask:(NSInteger)psgMask
{
    if([myKSS fileOpen])
        [myKSS setPsgMask:psgMask];
}

-(NSInteger)psgMask
{
        return [myKSS psgMask];
}

-(NSInteger)sccMask
{
        return [myKSS sccMask];
}

-(NSInteger)oplMask
{
        return [myKSS oplMask];
}

-(NSInteger)opllMask
{
        return [myKSS opllMask];
}

-(void)setSccMask:(NSInteger)sccMask
{
    if([myKSS fileOpen])
        [myKSS setSccMask:sccMask];
}

-(void)setOplMask:(NSInteger)oplMask
{
    if([myKSS fileOpen])
        [myKSS setOplMask:oplMask];
}


-(void)setOpllMask:(NSInteger)opllMask
{
    if([myKSS fileOpen])
        [myKSS setOpllMask:opllMask];
}
/*
-(void)setOpllPan:(NSInteger)channel value:(NSInteger)value
{
    if([myKSS fileOpen])
        [myKSS setOpllPan:channel value:value];
}
*/
- (void)togglePause
{
    if([myKSS fileOpen])
        [myKSS togglePause];
}
- (NSInteger)getVdpSpeed
{
    return [myKSS getVdpSpeed];
}

// La barre de progression : aller à cet instant. songMoved: revient du moteur, une fois arrivé.
- (void)seekTo:(int)seconds
{
    if ([myKSS fileOpen]) [myKSS seekTo:seconds];
}

- (void)songMoved:(int)seconds
{
    [_playerController songMoved:seconds];
}

- (void)setVdpSpeed:(NSInteger)vdpSpeed
{
    [myKSS setVdpSpeed:vdpSpeed];
}

- (void)resetTime
{
    [_playerController resetTime];
}

-(void)volumeChange:(id)volume
{
    [myKSS volumeChange:volume];
}

- (void)setEqualizerPoints:(const EqPoint *)points count:(int)count
{
    [myKSS setEqualizerPoints:points count:count];
}

- (void)setEqualizerEnabled:(id)status
{
    [myKSS setEqualizerEnabled: status];
}

- (void)setReverbWetness:(id)wetness
{
    [myKSS setReverbWetness:wetness];
}

// Menu Open Recent
- (BOOL)application:(NSApplication *)sender openFile:(NSString *)filename
{
    [_playerController openFiles:[NSArray arrayWithObject:filename]];
    return YES;
}

// Double-clic dans le Finder, ou fichier lâché sur l'icône (Dock ou Finder)
- (void)application:(NSApplication *)sender openFiles:(NSArray<NSString *> *)filenames
{
    NSArray *files = [[filenames copy] autorelease];
    // Au tour suivant : au lancement, le lecteur n'existe pas encore
    dispatch_async(dispatch_get_main_queue(), ^{
        if (_playerController == nil) _playerController = [[kssPlayer alloc] initWithWindowNibName:@"kssPlayer" coordinator:self];
        [_playerController openFiles:files];
    });
    [sender replyToOpenOrPrint:NSApplicationDelegateReplySuccess];
}

- (void)setBusVolume:(id)bus
{
    [myKSS setBusVolume:bus];
}


@end
