// Une boîte de dialogue dans le style de la table de mixage, à la place de NSAlert.

#import <Cocoa/Cocoa.h>

@interface darkAlert : NSObject

// Attend la réponse et renvoie le rang du bouton choisi, de 0 au dernier.
// Le premier bouton est le bouton principal (Entrée) ; Échap choisit le dernier.
// notes : un texte plus long, dans un cadre qui défile. nil s'il n'y en a pas.
+ (NSInteger)runWithTitle:(NSString *)title message:(NSString *)message notes:(NSString *)notes buttons:(NSArray *)buttons;

@end
