#import "localized.h"

NSString *L(NSString *english)
{
    NSString *text = [[NSBundle mainBundle] localizedStringForKey:english value:nil table:nil];
    if (![text isEqualToString:english]) return text;
    
    // Absent du catalogue : l'anglais, sans la précision pour le traducteur
    NSRange context = [english rangeOfString:@"|"];
    return context.location == NSNotFound ? english : [english substringToIndex:context.location];
}

NSString *LN(NSString *one, NSString *many, NSInteger count) { return L(count == 1 ? one : many); }

NSString *shownTitle(NSString *title)
{
    if ([title length] == 0) return L(@"Untitled");
    return [title isEqualToString:@"No title specified"] ? L(title) : title; // écrit par kssPlayer.m pour un .kss sans liste
}

NSString *shownLanguage(void)
{
    NSArray *languages = [[NSBundle mainBundle] preferredLocalizations];
    NSString *code = [languages count] ? [languages objectAtIndex:0] : @"en";
    return [code length] > 2 ? [code substringToIndex:2] : code; // « pt-BR » : « pt »
}

static void translateMenu(NSMenu *menu)
{
    [menu setTitle:L([menu title])];
    for (NSMenuItem *item in [menu itemArray])
    {
        if (![item isSeparatorItem]) [item setTitle:L([item title])];
        if ([item hasSubmenu]) translateMenu([item submenu]);
    }
}

void translateMenus(void)
{
    // Pendant awakeFromNib, le menu n'est pas toujours en place : dans ce cas, au tour suivant
    if ([NSApp mainMenu]) translateMenu([NSApp mainMenu]);
    else dispatch_async(dispatch_get_main_queue(), ^{ if ([NSApp mainMenu]) translateMenu([NSApp mainMenu]); });
}
