//
//  mixer.m
//  KSS-X
//
//  Created by Valken on 03.04.2026.
//

#import "mixer.h"

@interface mixer ()

@end

@implementation mixer

- (void)windowDidLoad {
    [super windowDidLoad];
    
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    
    // 2. Maintenant on boucle pour restaurer
    /*
        for (int i = 0; i < 41; i++) {
            
            // On cherche le slider DIRECTEMENT dans le conteneur des tranches
            // C'est beaucoup plus performant et fiable
            NSSlider *volSlider = [self.maTrancheAudio viewWithTag:200 + i];
            
            NSString *volKey = [NSString stringWithFormat:@"vol-%d", i];
            if (volSlider && [defaults objectForKey:volKey]) {
                [volSlider setFloatValue:[defaults floatForKey:volKey]];
                [_coordinator setBusVolume:volSlider];
            }

            NSSlider *panSlider = [self.maTrancheAudio viewWithTag:100 + i];
            NSString *panKey = [NSString stringWithFormat:@"pan-%d", i];
            if (panSlider && [defaults objectForKey:panKey]) {
                [panSlider setFloatValue:[defaults floatForKey:panKey] + 1.0f];
                [_coordinator setBusVolume:panSlider];
            }
        }
     */
    
    // On boucle sur vos pistes
    for (int i = 0; i < 41; i++) {
        
        // --- 1. Restauration du VOLUME (Tags 200 à 223) ---
        /*
        NSString *volKey = [NSString stringWithFormat:@"vol-%d", i];
        if ([defaults objectForKey:volKey]) {
            float savedVol = [defaults floatForKey:volKey];
            
            // On récupère le slider par son tag (200 + index du bus)
            NSSlider *volSlider = [self.window.contentView viewWithTag:200 + i];
            if (volSlider) {
                [volSlider setFloatValue:savedVol];
                // On informe le coordinateur pour caler le son sur le visuel
                [_coordinator setBusVolume:volSlider];
            }
        }
         */
        
        // --- 2. Restauration du PAN (Tags 100 à 123) ---
        NSString *panKey = [NSString stringWithFormat:@"pan-%u", i];
        if ([defaults objectForKey:panKey]) {
            float savedPan = [defaults floatForKey:panKey];
            
            // On récupère le slider par son tag (100 + index du bus)
            NSSlider *panSlider = [self.window.contentView viewWithTag:100 + i];
            if (panSlider) {
                NSLog(@"pan value %f", savedPan + 1.0f);
                // Rappel : Votre slider de Pan va de 0 à 2.
                // La valeur enregistrée est entre -1 et 1. On réajuste donc (+ 1.0)
                [panSlider setFloatValue:savedPan + 1.0f];
                [_coordinator setBusVolume:panSlider];
            }
        }
        
        
    }
}

- (instancetype)initWithWindowNibName:(NSString *)nibName coordinator:(id)coordinator {
    self = [super initWithWindowNibName:nibName];
    if (self) {
        self.coordinator = coordinator;
    }
    return self;
}

-(IBAction)setBusVolume:(NSSlider *)sender
{
    [_coordinator setBusVolume:sender];
}

- (void)awakeFromNib {
    [super awakeFromNib];

}
@end


