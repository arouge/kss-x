# KSS-X

**The music of the MSX, on your Mac.**

KSS-X plays the soundtracks of MSX games on macOS. Every voice is emulated, displayed, and yours to mix. You can even play it with another instrument.

[Website and download](https://www.city-hunter.org/kss-x/) · [User guide in seven languages](https://www.city-hunter.org/kss-x/guide.html)

| Player | Mixing desk |
| --- | --- |
| ![The KSS-X player: current song, oscilloscope and playlist](docs/player.webp) | ![The KSS-X mixing desk: one strip for each PSG and SCC voice](docs/mixing-desk.webp) |

![The KSS-X patchbay: cables between the voices, and the sound of the selected track](docs/patchbay.webp)

![The KSS-X tracker and score, side by side, on the same line of the song](docs/score.webp)

![Printing a score: the title, the names of the voices, and the first page](docs/print.webp)

![The OPLL page of the mixing desk, with the drums on their own strip](docs/mixing-desk-opll.webp)

## Features

- **Sound chips:** PSG, SCC and SCC+, OPLL (FM-PAC, MSX-MUSIC), OPL (MSX-AUDIO), OPL4 (MoonSound), SN76489.
- **Patchbay:** plug one voice into another, and its notes play with a new sound. Draw SCC waves, build FM instruments, or load your own samples.
- **MIDI:** send the notes to your synthesizers, to Logic or to GarageBand. Load the list of sounds of your instrument, and they follow the instruments of the song. The drums of the OPLL and the noise of the PSG go to a real drum kit.
- **Tracker:** see the notes of a song, one column per voice, with their place in the file. KSS-X finds them in the program of the game, without playing the song.
- **Score:** the same music on staves. It scrolls with the song, and you can adjust the tempo and the time signature.
- **Both at once:** the tracker and the score side by side, each with its own zoom.
- **Printing:** give the score a title and names for its voices, then print it or save it as a PDF.
- **MIDI files:** export one song or a whole selection, with one track per voice, the tempo and the loop points.
- **Progress bar:** click it or drag it to move within a song.
- **Mixing desk:** volume, pan, mute, solo and peak meter for every voice, and for the OPLL drums. Drag a tab out to give it its own window.
- **Live display:** waveforms, oscilloscopes and note names, voice by voice, and the spectrum of the final sound.
- **Drag songs out:** drop them in the Finder to get WAV files that sound like your mix.
- **One WAV per voice:** hold Option while dragging. Choose in the Preferences what the voices keep: volume, pan, equalizer, reverb, fade out. They do without your plugins.
- **Playlist:** search by title, multiple selection, and fade out at the end of songs.
- **Studio Mode:** a dark background on every screen, with the windows neatly arranged.
- **Effects rack:** the equalizer, the reverb and your own plugins, Audio Units or VST3, in the order you want. Up to 12 effects.
- **Equalizer:** parametric, with up to 12 points and six shapes over the live spectrum.
- **Seven languages:** English, French, Italian, Spanish, Portuguese, Japanese and Korean.
- **Export:** a whole playlist to WAV files.
- **Drop files in:** on the player, on the Dock icon, or with a double-click in the Finder.
- **Files:** `kss`, `mgs`, `bgm`, `bgr`, `mbm`, `mpk`, `opx`, `vgm`, `vgz`, `m3u`, `k3u`, and `zip` archives without unpacking them. VGM files play when they only use the chips above.

## Requirements

macOS 14 or later.

The version on the website is signed and notarized by Apple. A version you build yourself is only signed on your Mac.

## Building

Open the project in Xcode and build the KSS-X target.

- C++ Language Dialect: C++17 or GNU++17, for the OPL4 emulation.
- Links with `libz.tbd`, for zip archives.
- Most files use manual reference counting, not ARC.

The windows are drawn in code, in the same style: `kssPlayer`, `mixingDesk`, `patchBay`, `equalizer`, `exportwave`, `preferencesController`, `aboutWindow`, `darkAlert` and `studioMode`.

`patchBay` holds the cables. `libkss/kssroute` sends the notes from one chip to another, and `libkss/kssmidi` sends them to MIDI instruments. `libkss/midiNames` reads the lists of sounds.

`libkss/vgm` plays the VGM files: it writes to the chips in place of the MSX processor.

`libkss/effectChain` runs the effects, one after the other, for playback and for WAV files. `libkss/vstRack` is the window of the rack, and `libkss/pluginWindow` shows the window of a plugin. `libkss/vsthost` loads the VST3 plugins, in plain C: the Steinberg SDK is not needed.

`libkss/tracker` finds the score of a song: a small Z80 runs the program of the game, and keeps track of where every byte sent to the sound chips came from. `libkss/scoreSheet` finds the tempo and the measures, and writes the notes. `libkss/midiFile` turns them into a MIDI file. `libkss/trackerWindow` and `libkss/scoreView` draw them, and `libkss/scorePrint` lays the score out on paper.

`kss.entitlements` lets the signed version load plugins made by others.

`parametricEQ` computes the equalizer. The texts are translated in `Localizable.xcstrings`.

`waveDrag` turns dragged songs into WAV files, and `soundSpectrum` analyzes the sound at the end of the audio chain.

## MoonSound wave ROM

The 24 wave voices of the MoonSound need the YRW801 ROM (exactly 2 MB). It is copyrighted and **not included**. If you have your own, name it `yrw801.rom` and put it in:

```
~/Library/Application Support/KSS-X/
```

Without it, the FM part plays normally, and the patchbay can still use your own samples. Please never add this file to the repository, or music you don't own.

## Credits

| Component | Author | License |
| --- | --- | --- |
| [libkss](https://github.com/digital-sound-antiques), emu2149, emu2212, emu2413, emu8950, emu76489 | Mitsutaka Okazaki | ISC-style and MIT |
| [ymfm](https://github.com/aaronsgiles/ymfm) (modified for KSS-X) | Aaron Giles | BSD 3-Clause |
| Table of the MoonSound instruments, from the Linux kernel | Clemens Ladisch | BSD 2-Clause |
| [NEZplug](http://nezplug.sourceforge.net/), KMZ80, MBM2KSS | Mamiya | |
| [VST 3 interface](https://github.com/steinbergmedia/vst3sdk) | Steinberg Media Technologies GmbH | MIT |
| Music symbols, from the [Bravura](https://github.com/steinbergmedia/bravura) font | Steinberg Media Technologies GmbH | SIL Open Font License 1.1 |
| MGSDRV | GIGAMIX / Ain | belongs to its author |
| KINROU5 | Keiichi Kuroda | belongs to its author |
| MPK | K-KAZ | belongs to its author |
| OPX4KSS, with OPLLDriver | Mikasen, Ring | belongs to its authors |

MoonSound envelopes, vibrato and LFO were checked against the OPL4 emulation of openMSX and libvgm, which Valley Bell matched to recordings of a real chip. Parts of KSS-X were written with the help of Claude (Anthropic).

VST is a trademark of Steinberg Media Technologies GmbH.

The complete license texts are in `credits.rtf`.

## License

The KSS-X code is released under the [MIT license](LICENSE). Third-party components keep their own licenses and authors.
