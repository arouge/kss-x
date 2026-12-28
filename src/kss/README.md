# KSS-X

**The music of the MSX, on your Mac.**

KSS-X plays the soundtracks of MSX games on macOS. Every voice is emulated, displayed, and yours to mix.

[Website and download](https://www.city-hunter.org/kss-x/)

| Player | Mixing desk |
| --- | --- |
| ![The KSS-X player: current song, oscilloscope and playlist](docs/player.webp) | ![The KSS-X mixing desk: one strip for each PSG and SCC voice](docs/mixing-desk.webp) |

## Features

- **Sound chips:** PSG, SCC and SCC+, OPLL (FM-PAC, MSX-MUSIC), OPL (MSX-AUDIO), OPL4 (MoonSound), SN76489.
- **Mixing desk:** volume, pan, mute, solo and peak meter for every voice. Drag a tab out to give it its own window.
- **Live display:** waveforms, oscilloscopes and note names, voice by voice, and the spectrum of the final sound.
- **Drag songs out:** drop them in the Finder to get WAV files that sound like your mix.
- **One WAV per voice:** hold Option while dragging. Choose in the Preferences what the voices keep: volume, pan, equalizer, reverb, fade out.
- **Playlist:** search by title, multiple selection, and fade out at the end of songs.
- **Studio Mode:** a dark background on every screen, with the windows neatly arranged.
- **Effects:** nine-fader equalizer and reverb.
- **Export:** a whole playlist to WAV files.
- **Drop files in:** on the player, on the Dock icon, or with a double-click in the Finder.
- **Files:** `kss`, `mgs`, `bgm`, `bgr`, `mbm`, `mpk`, `opx`, `m3u`, `k3u`, and `zip` archives without unpacking them.

## Requirements

macOS 12 or later.

If macOS blocks the first launch, open **System Settings > Privacy & Security**, scroll down and click **Open Anyway** next to KSS-X.

## Building

Open the project in Xcode and build the KSS-X target.

- C++ Language Dialect: C++17 or GNU++17, for the OPL4 emulation.
- Links with `libz.tbd`, for zip archives.
- Most files use manual reference counting, not ARC.

The windows are drawn in code, in the same style: `kssPlayer`, `mixingDesk`, `equalizer`, `exportwave`, `preferencesController`, `aboutWindow`, `darkAlert` and `studioMode`.

`waveDrag` turns dragged songs into WAV files, and `soundSpectrum` analyzes the sound at the end of the audio chain.

## MoonSound wave ROM

The 24 wave voices of the MoonSound need the YRW801 ROM (exactly 2 MB). It is copyrighted and **not included**. If you have your own, name it `yrw801.rom` and put it in:

```
~/Library/Application Support/KSS-X/
```

Without it, the FM part plays normally. Please never add this file to the repository, or music you don't own.

## Credits

| Component | Author | License |
| --- | --- | --- |
| [libkss](https://github.com/digital-sound-antiques), emu2149, emu2212, emu2413, emu8950, emu76489 | Mitsutaka Okazaki | ISC-style and MIT |
| [ymfm](https://github.com/aaronsgiles/ymfm) (modified for KSS-X) | Aaron Giles | BSD 3-Clause |
| [NEZplug](http://nezplug.sourceforge.net/), KMZ80, MBM2KSS | Mamiya | |
| MGSDRV | GIGAMIX / Ain | belongs to its author |
| KINROU5 | Keiichi Kuroda | belongs to its author |
| MPK | K-KAZ | belongs to its author |
| OPX4KSS, with OPLLDriver | Mikasen, Ring | belongs to its authors |

MoonSound envelopes, vibrato and LFO were checked against the OPL4 emulation of openMSX and libvgm, which Valley Bell matched to recordings of a real chip. Parts of KSS-X were written with the help of Claude (Anthropic).

The complete license texts are in `credits.rtf`.

## License

The KSS-X code is released under the [MIT license](LICENSE). Third-party components keep their own licenses and authors.
