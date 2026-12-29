// Une boîte de dialogue dans le style de la table de mixage, à la place de NSAlert.

#import <Cocoa/Cocoa.h>

@interface darkAlert : NSObject

// Attend la réponse et renvoie le rang du bouton choisi, de 0 au dernier.
// Le premier bouton est le bouton principal (Entrée) ; Échap choisit le dernier.
// notes : un texte plus long, dans un cadre qui défile. nil s'il n'y en a pas.
+ (NSInteger)runWithTitle:(NSString *)title message:(NSString *)message notes:(NSString *)notes buttons:(NSArray *)buttons;

@end

// Les panneaux Ouvrir et Enregistrer. macOS ne retient qu'un dossier pour toute l'appli :
// ici, chaque sorte de fichier retrouve le sien, même après avoir quitté KSS-X.
extern NSString * const musicFolder;     // musiques et listes
extern NSString * const equalizerFolder; // réglages de l'égaliseur
extern NSString * const exportFolder;    // destination des WAV

// Comme [panel runModal], en partant du dernier dossier de cette sorte
extern NSInteger runPanel(NSSavePanel *panel, NSString *folderKey);
