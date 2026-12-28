============================================================
KSS-X 1.2 | The music of the MSX, on your Mac
============================================================

Thank you for downloading KSS-X!

KSS-X plays the soundtracks of MSX games. Every voice of every
sound chip is emulated, displayed, and yours to mix.

Requires macOS 12 or later.


INSTALLING
------------------------------------------------------------
Drag KSS-X to your Applications folder.

If macOS blocks the first launch:
  1. Open System Settings > Privacy & Security.
  2. Scroll down.
  3. Click "Open Anyway" next to KSS-X.


PLAYING MUSIC
------------------------------------------------------------
Drop a file on the player or on the KSS-X icon, double-click
it in the Finder, or choose File > Open:

  Music      kss, mgs, bgm, bgr, mbm, mpk, opx
  Playlists  m3u, k3u
  Archives   zip (no need to unpack them; a double-click in
             the Finder still unpacks them)

Double-click a song to play it, or select it and press Return.
Click the time to see the remaining time instead.

Songs fade out at the end, for as long as the playlist says,
or 5 seconds if it says nothing. IGNORE TIME plays a song
endlessly, without a fade.

A kss file without a playlist shows 256 numbered tracks. Many
of them are silent or are sound effects: this is normal.

KSS-X comes without music. The songs belong to their composers
and publishers.


MAKING WAV FILES
------------------------------------------------------------
Drag songs from the playlist to the Finder. You get what you
hear, with the mixing desk, the equalizer and the reverb. Only
the main volume is left out.

  08-Title.wav       one song, numbered as in the playlist
  Option + drag      a folder with one WAV per voice

Only the voices that play something get a file. Preferences >
Separate voices sets what they keep: volume, pan, equalizer,
reverb and fade out. Without pan and reverb, they are centered
and in mono, ready to remix.

The Export window turns a whole playlist into WAV files. It
ignores the volumes of the mixing desk.


THE WINDOWS
------------------------------------------------------------
Player        The current song, its waveform and spectrum, and
              the playlist, which you can search by title.
Mixing Desk   Volume, pan, mute, solo and peak meter for every
              voice. Drag a tab out to give it its own window.
Equalizer     Nine faders, reverb and main volume. Double-click
              an equalizer fader to set it back to zero.
Export        Turns a whole playlist into WAV files.
Studio Mode   A dark background on every screen, with your
              windows neatly arranged. Press Esc to leave.


SHORTCUTS
------------------------------------------------------------
Space          Play / pause
Cmd O          Open a file
Cmd F          Search the playlist
Cmd A          Select all the songs
Cmd 1          Player
Cmd 2          Mixing Desk
Cmd 7          Equalizer
Cmd 8          Export
Shift Cmd F    Studio Mode
Cmd ,          Preferences

The play, next and previous keys of your keyboard also work,
even when KSS-X is in the background.


SOUND CHIPS
------------------------------------------------------------
PSG            AY-3-8910, YM2149
SCC, SCC+      Konami
OPLL           FM-PAC, MSX-MUSIC
OPL            MSX-AUDIO
OPL4           MoonSound
SN76489

The 24 wave voices of the MoonSound need the YRW801 ROM, which
is not included. If you have your own (exactly 2 MB), name it
yrw801.rom and put it in this folder of your home:

  Library/Application Support/KSS-X

Without it, the FM part of the MoonSound plays normally.


FREE SOFTWARE
------------------------------------------------------------
KSS-X is free, and its code is released under the MIT license.

  Website      https://www.city-hunter.org/kss-x/
  Source code  https://github.com/arouge/kss-x

It is built on the work of Mitsutaka Okazaki (libkss and the
sound chip emulators), Aaron Giles (ymfm) and Mamiya (NEZplug).
The complete credits and licenses are in KSS-X > About KSS-X.

------------------------------------------------------------
Alex Rouge
Built for those who still hear the scanlines.
