============================================================
KSS-X 1.7 | The music of the MSX, on your Mac
============================================================

Thank you for downloading KSS-X!

KSS-X plays the soundtracks of MSX games. Every voice of every
sound chip is emulated, displayed, and yours to mix. You can
even play it with another instrument.

The complete user guide, in seven languages:

  https://www.city-hunter.org/kss-x/guide.html

Requires macOS 14 or later.


INSTALLING
------------------------------------------------------------
Drag KSS-X to your Applications folder. The first time, macOS
tells you that it was downloaded from the internet: click Open.

KSS-X speaks English, French, Italian, Spanish, Portuguese,
Japanese and Korean. It follows the language of your Mac.


PLAYING MUSIC
------------------------------------------------------------
Drop a file on the player or on the KSS-X icon, double-click
it in the Finder, or choose File > Open:

  Music      kss, mgs, bgm, bgr, mbm, mpk, opx, vgm, vgz
  Playlists  m3u, k3u
  Archives   zip (no need to unpack them; a double-click in
             the Finder still unpacks them)

Double-click a song to play it, or select it and press Return.
Click the time to see the remaining time instead. Click or drag
the progress bar to move within the song.

Songs fade out at the end, for as long as the playlist says,
or 5 seconds if it says nothing. IGNORE TIME plays a song
endlessly, without a fade.

A kss file without a playlist shows 256 numbered tracks. Many
of them are silent or are sound effects: this is normal.

A vgm file holds one song. KSS-X plays those that use the sound
chips of the MSX, and tells you when a chip is missing.

KSS-X comes without music. The songs belong to their composers
and publishers.


MAKING WAV FILES
------------------------------------------------------------
Drag songs from the playlist to the Finder. You get what you
hear, with the patchbay, the mixing desk and the effects rack.
Only the main volume is left out.

  08-Title.wav       one song, numbered as in the playlist
  Option + drag      a folder with one WAV per voice

Only the voices that play something get a file. Preferences >
Separate voices sets what they keep: volume, pan, equalizer,
reverb and fade out. Without pan and reverb, they are centered
and in mono, ready to remix. They do without your plugins.

The Export window turns a whole playlist into WAV files. It
ignores the volumes of the mixing desk.


THE TRACKER AND THE SCORE
------------------------------------------------------------
Right-click a song in the playlist to see its music:

  Show Tracker      the notes, one column per voice
  Show Score        the same music as sheet music
  Export as MIDI    a MIDI file, with one track per voice

KSS-X reads the notes in the program of the game. The song does
not have to play. When it does, both views follow it.

In the tracker, DETAILS shows how long each note lasts and where
it is in the file. Drag the edge of a column to resize it.

In the score, click the tempo to type another one, and click the
time signature or the smallest note to change them. Right-click
a note to start a measure on it. AUTO goes back to what KSS-X
found. Your changes also go into the MIDI file.

The button between TRACKER and SCORE shows both side by side.
Zoom with the magnifying glass, a pinch on the trackpad, or
Cmd + and Cmd -.

PRINT asks for a title, a subtitle and the names of the voices,
then prints the score. macOS can also save it as a PDF.

The PSG has no drums, only noise. KSS-X writes its hits on a
staff of their own, PERC.

Select several songs to export them all at once. The loop is
marked with loopStart and loopEnd.

Sound effects often have no score, and vgm files never do: they
are recordings of the sound chips.


THE PATCHBAY
------------------------------------------------------------
Play the notes of one voice with the sound of another. Drag a
cable from a track to the one whose sound you want. Double-click
a track to unplug it.

Click a track to change its sound:

  SCC          draw the wave
  FM           build an instrument
  Wave         one of the 128 instruments of the MoonSound ROM,
               or your own samples, even a whole zip of them

MIDI: click +, then plug a track into your synthesizer. With
"KSS-X (for other applications)", Logic and GarageBand can play
the music too. Load the list of sounds of your instrument, and
FOLLOW changes them with the instruments of the song.

The five OPLL drums share a single cable, called RHYTHM. The
noise of the PSG has its own, called NOISE.

The cables stay from one song to the next. BYPASS plays the song
as it was written, and CLEAR unplugs everything.


THE EFFECTS RACK
------------------------------------------------------------
The music goes through the effects from top to bottom: the
equalizer, the reverb, and your own plugins. Drag a line to
change the order.

"Add an effect" shows the Audio Units and the VST3 effects of
your Mac. Click a line to open the window of the effect. BYPASS
turns it off, and the cross removes it. You can use up to 12
effects, and KSS-X remembers their settings.

KSS-X looks for VST3 plugins in these folders:

  /Library/Audio/Plug-Ins/VST3
  Library/Audio/Plug-Ins/VST3, in your home

Instruments and older VST2 plugins do not work. If a plugin
makes KSS-X quit while it starts, KSS-X sets it aside the next
time. Click its line to try it again.


THE WINDOWS
------------------------------------------------------------
Player        The current song, its waveform and spectrum, and
              the playlist, which you can search by title.
Mixing Desk   Volume, pan, mute, solo and peak meter for every
              voice. Drag a tab out to give it its own window.
Patchbay      Plays each voice with the sound of another one, or
              on your MIDI instruments.
Equalizer     Up to 12 points over the live spectrum, reverb and
              main volume. Double-click adds or removes a point.
Effects Rack  The order of the effects, and your plugins.
Tracker       The notes of a song, in columns or as a score.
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
Cmd 3          Patchbay
Cmd 4          Effects Rack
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

Without it, the FM part of the MoonSound plays normally, and
the wave tracks of the patchbay still play your own samples.


FREE SOFTWARE
------------------------------------------------------------
KSS-X is free, and its code is released under the MIT license.

  Website      https://www.city-hunter.org/kss-x/
  Source code  https://github.com/arouge/kss-x

It is built on the work of Mitsutaka Okazaki (libkss and the
sound chip emulators), Aaron Giles (ymfm) and Mamiya (NEZplug).
The table of MoonSound instruments is by Clemens Ladisch.
The music symbols come from Bravura, a font by Steinberg.
VST is a trademark of Steinberg Media Technologies GmbH.
The complete credits and licenses are in KSS-X > About KSS-X.

------------------------------------------------------------
Alex Rouge
Built for those who still hear the scanlines.
