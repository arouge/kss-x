// Accueille un effet VST3 : le charge, lui donne le son, garde ses réglages et ouvre sa fenêtre.
// En C, sans Cocoa : vstRack.m s'occupe de l'écran.
//
// Tout s'appelle depuis le fil principal, sauf VST_process, fait pour le fil audio : ni attente, ni allocation.

#ifndef VSTHOST_H
#define VSTHOST_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    VstOk = 0,
    VstNotLoaded,   // le Mac refuse de charger le fichier : voir detail
    VstNotVst3,     // chargé, mais ce n'est pas un VST3
    VstNoEffect,    // rien dedans qui transforme du son : un instrument, par exemple
    VstRefused      // le plugin n'a pas voulu démarrer
} VSTERROR;

typedef struct VST_MODULE VST_MODULE; // un fichier .vst3. Une fois chargé, il le reste : le décharger ferait planter certains plugins
typedef struct VSTHOST VSTHOST;       // un plugin qui tourne

typedef struct { uint8_t id[16]; char name[64], vendor[64]; } VST_CLASS;

VST_MODULE *VST_open(const char *path, VSTERROR *error, char *detail, int detailSize);
int  VST_effects(VST_MODULE *module, VST_CLASS *list, int most); // les effets du fichier : un seul, le plus souvent

VSTHOST *VST_new(VST_MODULE *module, const uint8_t id[16], double rate, int offline, VSTERROR *error);
void VST_delete(VSTHOST *host);
void VST_set_rate(VSTHOST *host, double rate);
void VST_reset(VSTHOST *host); // entre deux morceaux exportés : oublie les échos du précédent

// Transforme le son sur place. step : 1 pour deux tampons séparés, 2 s'ils sont entrelacés.
void VST_process(VSTHOST *host, float *left, float *right, int step, int frames);

// En marche ou contourné, avec un court fondu. VST_is_dry : le fondu est fini, ou plus personne ne joue.
void VST_set_on(VSTHOST *host, int on, int now);
int  VST_is_dry(VSTHOST *host);

// Les réglages. VST_get_state donne un bloc à rendre avec free, ou NULL.
void *VST_get_state(VSTHOST *host, int *size);
int  VST_set_state(VSTHOST *host, const void *data, int size);

// De temps en temps : les aiguilles de la fenêtre du plugin, et ce qu'il a demandé
void VST_idle(VSTHOST *host);

// Sa fenêtre. parent : une NSView. resize est appelée quand le plugin veut une autre taille.
typedef void (*VST_RESIZE)(void *context, int width, int height);
int  VST_open_view(VSTHOST *host, void *parent, VST_RESIZE resize, void *context, int *width, int *height); // 0 : il n'en a pas
void VST_close_view(VSTHOST *host);
int  VST_view_resizes(VSTHOST *host);
void VST_fit_view(VSTHOST *host, int *width, int *height);   // la taille permise la plus proche
void VST_size_view(VSTHOST *host, int width, int height);

#ifdef __cplusplus
}
#endif
#endif
