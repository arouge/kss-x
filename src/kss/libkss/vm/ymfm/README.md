Subset of [ymfm](https://github.com/aaronsgiles/ymfm) by Aaron Giles (BSD 3-Clause, commit 7c14828),
used for the YMF278B (OPL4) of the MoonSound.

Local changes, all in the wave table part and marked with `libkss:`

- linear interpolation between samples, as on the real chip (upstream takes the nearest one)
- octave -8 freezes the sample instead of shifting by a negative count
- vibrato depth follows the octave (upstream adds it unscaled, which makes it nearly inaudible)
- envelope steps are applied once, not twice (decays were twice too fast)
- the envelope is silent below -60dB and the attack starts from there
- pseudo reverb uses register rate 5, that is an effective rate of 20
- the LFO reset bit holds the LFO, and takes effect at once
- `m_prepare_count` is initialized

The timing, vibrato and LFO behaviour was checked by measuring the output of libvgm's OPL4 core, which was
matched to recordings of a real chip. No code was taken from it.
