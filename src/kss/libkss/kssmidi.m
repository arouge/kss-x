#import "kssmidi.h"
#import <CoreMIDI/CoreMIDI.h>
#include <mach/mach_time.h>
#include <math.h>

NSString * const kssMidiChanged = @"kssMidiChanged";

typedef struct {
    BOOL used, present;
    BOOL ours;               // le port virtuel de KSS-X
    MIDIEndpointRef endpoint;
    int  identifier;
    unsigned char channel;   // 0 à 15
    unsigned char program;   // 0 : aucun
    short bank;              // -1 : aucune
    BOOL follow;             // le son change avec le morceau : ne pas y toucher
    unsigned char volume;
    volatile uint32_t held[4]; // les notes en cours, un bit chacune : la rythmique en a plusieurs
} MidiSlot;

static MidiSlot slots[ROUTE_MIDIS];
static NSString *slotNames[ROUTE_MIDIS];
static MIDIClientRef client;
static MIDIPortRef port;
static MIDIEndpointRef ourSource;
static volatile BOOL faded;

uint64_t kssHostNow(void) { return mach_absolute_time(); }

uint64_t kssHostTicks(double seconds)
{
    static mach_timebase_info_data_t base;
    if (base.denom == 0) mach_timebase_info(&base);
    return (uint64_t)(seconds * 1e9 * base.denom / base.numer);
}

@interface kssMidi ()
+ (void)findDevices;
@end

@implementation kssMidi

static NSString *nameOf(MIDIEndpointRef endpoint)
{
    CFStringRef name = NULL;
    if (MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &name) != noErr || !name)
        if (MIDIObjectGetStringProperty(endpoint, kMIDIPropertyName, &name) != noErr || !name) return @"MIDI";
    return [(NSString *)name autorelease];
}

static int identifierOf(MIDIEndpointRef endpoint)
{
    SInt32 identifier = 0;
    MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &identifier);
    return (int)identifier;
}

// CoreMIDI prévient sur le fil qui a créé le client : le principal
static void midiNotice(const MIDINotification *message, void *context)
{
    if (message->messageID != kMIDIMsgSetupChanged) return;
    [kssMidi findDevices];
    [[NSNotificationCenter defaultCenter] postNotificationName:kssMidiChanged object:nil];
}

+ (BOOL)open
{
    if (client) return YES;
    if (MIDIClientCreate(CFSTR("KSS-X"), midiNotice, NULL, &client) != noErr) return NO;
    MIDIOutputPortCreate(client, CFSTR("KSS-X"), &port);
    if (MIDISourceCreate(client, CFSTR("KSS-X"), &ourSource) == noErr)
        MIDIObjectSetIntegerProperty(ourSource, kMIDIPropertyUniqueID, 0x4B535358); // toujours le même : Logic s'en souvient
    return YES;
}

static void sendTo(const MidiSlot *slot, const unsigned char *bytes, int length, uint64_t time)
{
    if (!slot->used || !slot->present) return;
    unsigned char room[64];
    MIDIPacketList *list = (MIDIPacketList *)room;
    MIDIPacket *packet = MIDIPacketListInit(list);
    packet = MIDIPacketListAdd(list, sizeof(room), packet, time, length, bytes);
    if (!packet) return;
    if (slot->ours) MIDIReceived(ourSource, list);
    else MIDISend(port, slot->endpoint, list);
}

static void send3(const MidiSlot *slot, int status, int a, int b, uint64_t time)
{
    unsigned char bytes[3] = { (unsigned char)(status | slot->channel), (unsigned char)a, (unsigned char)b };
    sendTo(slot, bytes, 3, time);
}

// Le son, puis la molette de hauteur à 2 demi-tons : la MT-32 oublie ce réglage à chaque changement de son
static void sendSound(const MidiSlot *slot, uint64_t time)
{
    if (slot->program)
    {
        if (slot->bank >= 0)
        {
            send3(slot, 0xB0, 0, slot->bank >> 7, time);
            send3(slot, 0xB0, 32, slot->bank & 127, time);
        }
        unsigned char bytes[2] = { (unsigned char)(0xC0 | slot->channel), (unsigned char)(slot->program - 1) };
        sendTo(slot, bytes, 2, time);
    }
    send3(slot, 0xB0, 101, 0, time);
    send3(slot, 0xB0, 100, 0, time);
    send3(slot, 0xB0, 6, 2, time);
    send3(slot, 0xB0, 38, 0, time);
    send3(slot, 0xB0, 101, 127, time); // on referme ce réglage
    send3(slot, 0xB0, 100, 127, time);
}

// Ce que l'appareil doit savoir avant la première note
static void prepareSlot(const MidiSlot *slot)
{
    uint64_t now = kssHostNow();
    sendSound(slot, now);
    send3(slot, 0xB0, 7, slot->volume, now);
    send3(slot, 0xB0, 11, 127, now);
}

static void releaseSlot(MidiSlot *slot)
{
    // Des notes sont déjà parties, datées un peu plus tard : on relâche maintenant, puis encore une fois après elles
    uint32_t held[4];
    for (int i = 0; i < 4; i++) { held[i] = slot->held[i]; slot->held[i] = 0; }
    uint64_t now = kssHostNow();
    if (slot->used && slot->present && !slot->ours) MIDIFlushOutput(slot->endpoint);
    for (int again = 0; again < 2; again++)
    {
        uint64_t time = now + (again ? kssHostTicks(0.25) : 0);
        for (int note = 0; note < 128; note++) if (held[note >> 5] >> (note & 31) & 1) send3(slot, 0x80, note, 64, time);
        send3(slot, 0xB0, 123, 0, time); // toutes les notes
    }
}

+ (NSArray *)devices
{
    if (![self open]) return [NSArray array];
    NSMutableArray *all = [NSMutableArray array];
    if (ourSource) [all addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:0], @"id", @"KSS-X", @"name", nil]];
    ItemCount count = MIDIGetNumberOfDestinations();
    for (ItemCount i = 0; i < count; i++)
    {
        MIDIEndpointRef endpoint = MIDIGetDestination(i);
        if (!endpoint) continue;
        [all addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:identifierOf(endpoint)], @"id", nameOf(endpoint), @"name", nil]];
    }
    return all;
}

+ (void)findDevice:(int)index
{
    MidiSlot *slot = &slots[index];
    BOOL before = slot->present;
    MIDIEndpointRef found = 0, namesake = 0;
    slot->ours = slot->identifier == 0;
    if (!slot->ours)
    {
        ItemCount count = MIDIGetNumberOfDestinations();
        for (ItemCount i = 0; i < count; i++)
        {
            MIDIEndpointRef endpoint = MIDIGetDestination(i);
            if (identifierOf(endpoint) == slot->identifier) found = endpoint;
            else if ([nameOf(endpoint) isEqualToString:slotNames[index]]) namesake = endpoint;
        }
        if (!found) found = namesake;
    }
    slot->endpoint = found;
    slot->present = slot->ours ? ourSource != 0 : found != 0;
    if (slot->present && !before) prepareSlot(slot);
}

+ (void)findDevices
{
    for (int i = 0; i < ROUTE_MIDIS; i++) if (slots[i].used) [self findDevice:i];
}

+ (void)setSlot:(int)index device:(int)identifier name:(NSString *)name channel:(int)channel bank:(int)bank program:(int)program follow:(BOOL)follow volume:(int)volume
{
    if (index < 0 || index >= ROUTE_MIDIS) return;
    MidiSlot *slot = &slots[index];
    if (!name && !slot->used) return;
    if (name && ![self open]) return;
    
    // Un autre appareil ou un autre canal : la note en cours s'arrête sur l'ancien
    BOOL moved = !name || !slot->used || slot->identifier != identifier || slot->channel != channel - 1;
    if (moved && slot->used) releaseSlot(slot);
    
    NSString *kept = [name copy];
    [slotNames[index] release];
    slotNames[index] = kept;
    if (!name)
    {
        slot->used = slot->present = NO;
        return;
    }
    slot->identifier = identifier;
    slot->channel = (unsigned char)((channel - 1) & 15);
    if (!follow || !slot->follow || !slot->used)
    {
        slot->program = (unsigned char)(program < 0 ? 0 : program > 128 ? 128 : program);
        slot->bank = (short)(bank < 0 || bank > 16383 ? -1 : bank);
    }
    slot->follow = follow;
    slot->volume = (unsigned char)(volume < 0 ? 0 : volume > 127 ? 127 : volume);
    if (moved)
    {
        slot->present = NO;
        for (int i = 0; i < 4; i++) slot->held[i] = 0;
        slot->used = YES;
        [self findDevice:index]; // l'appareil reçoit ses réglages
    }
    else prepareSlot(slot);
}

+ (BOOL)isPresent:(int)slot { return slot >= 0 && slot < ROUTE_MIDIS && slots[slot].used && slots[slot].present; }

+ (void)playEvents:(const ROUTE_EVENT *)events count:(int)count from:(uint64_t)hostTime
{
    for (int i = 0; i < count; i++)
    {
        const ROUTE_EVENT *e = &events[i];
        if (e->slot >= ROUTE_MIDIS) continue;
        MidiSlot *slot = &slots[e->slot];
        uint64_t time = hostTime + kssHostTicks(e->at / 44100.0);
        switch (e->kind)
        {
            case ROUTE_NOTE_ON:
                send3(slot, 0x90, e->note, e->value, time);
                slot->held[(e->note & 127) >> 5] |= 1u << (e->note & 31);
                break;
            case ROUTE_NOTE_OFF:
                send3(slot, 0x80, e->note, 64, time);
                slot->held[(e->note & 127) >> 5] &= ~(1u << (e->note & 31));
                break;
            case ROUTE_PROGRAM:
                slot->program = e->note;
                slot->bank = (short)((int)e->value - 1);
                sendSound(slot, time);
                break;
            case ROUTE_BEND:       send3(slot, 0xE0, e->value & 127, e->value >> 7, time); break;
            case ROUTE_EXPRESSION: send3(slot, 0xB0, 11, e->value, time); break;
        }
    }
}

+ (void)fade:(float)gain at:(uint64_t)hostTime
{
    if (gain >= 1.0f && !faded) return;
    faded = gain < 1.0f;
    for (int i = 0; i < ROUTE_MIDIS; i++)
        if (slots[i].used) send3(&slots[i], 0xB0, 7, (int)lroundf(slots[i].volume * sqrtf(gain > 1.0f ? 1.0f : gain)), hostTime);
}

+ (void)silence
{
    for (int i = 0; i < ROUTE_MIDIS; i++) if (slots[i].used) releaseSlot(&slots[i]);
}

+ (void)test:(int)index
{
    if (![self isPresent:index]) return;
    MidiSlot *slot = &slots[index];
    uint64_t now = kssHostNow();
    send3(slot, 0xE0, 0, 64, now);
    send3(slot, 0x90, 60, 100, now);
    send3(slot, 0x80, 60, 64, now + kssHostTicks(0.5));
}

@end
