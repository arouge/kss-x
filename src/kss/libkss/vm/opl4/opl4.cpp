/*
 * opl4.cpp - YMF278B (OPL4) for libkss, on top of ymfm.
 */
#include "opl4.h"

#include <algorithm>
#include <cstring>
#include <memory>
#include <new>
#include <vector>

#include "../ymfm/ymfm_opl.h"

namespace {

const uint32_t CHIP_CLOCK = 33868800; /* 44100Hz x 768 */
const uint32_t CLOCKS_PER_SAMPLE = 768;
const uint32_t CHIP_RATE = CHIP_CLOCK / CLOCKS_PER_SAMPLE;

/* Headroom next to the other chips. One full scale FM voice is then 6dB above a MSX-AUDIO one with the FM
   level of register F8H at 0dB, and 3dB below it at -9dB, the value after a reset. */
const int32_t OUTPUT_DIV = 2;

class Bus : public ymfm::ymfm_interface {
public:
  std::vector<uint8_t> rom, ram;
  uint32_t ram_used; /* bytes written so far, counted from the start of the RAM */
  int32_t timer[2];

  Bus() : ram(OPL4_RAM_SIZE, 0), ram_used(0) { timer[0] = timer[1] = -1; }

  void reset() {
    std::fill(ram.begin(), ram.begin() + ram_used, 0);
    ram_used = 0;
    timer[0] = timer[1] = -1;
  }

  void clock(int32_t clocks) {
    for (int i = 0; i < 2; i++) {
      if (timer[i] < 0)
        continue;
      timer[i] -= clocks;
      if (timer[i] <= 0) {
        timer[i] = -1;
        m_engine->engine_timer_expired(i);
      }
    }
  }

  void ymfm_set_timer(uint32_t n, int32_t clocks) override {
    if (n < 2)
      timer[n] = clocks < 0 ? -1 : std::max<int32_t>(clocks, 1);
  }

  uint8_t ymfm_external_read(ymfm::access_class type, uint32_t adr) override {
    if (type != ymfm::ACCESS_PCM)
      return 0;
    adr &= 0x3fffff;
    if (adr >= OPL4_ROM_SIZE)
      return ram[adr - OPL4_ROM_SIZE];
    return adr < rom.size() ? rom[adr] : 0;
  }

  void ymfm_external_write(ymfm::access_class type, uint32_t adr, uint8_t data) override {
    if (type != ymfm::ACCESS_PCM)
      return;
    adr &= 0x3fffff;
    if (adr < OPL4_ROM_SIZE)
      return;
    adr -= OPL4_ROM_SIZE;
    ram[adr] = data;
    ram_used = std::max(ram_used, adr + 1);
  }
};

/* ymf278b::generate, but FM and wave are kept apart and the channels can be muted. */
class Chip : public ymfm::ymf278b {
public:
  explicit Chip(ymfm::ymfm_interface &bus) : ymf278b(bus) {}

  void split(int32_t out[4], uint32_t fm_mask, uint32_t wave_mask) {
    static const int16_t scale[8] = {0x7fa, 0x5a4, 0x3fd, 0x2d2, 0x1fe, 0x169, 0xff, 0};

    /* the FM part runs at 49.5kHz: 192 ticks for 171 samples */
    m_fm_pos += 192 - 171;
    if (m_fm_pos >= 171) {
      m_fm.clock(fm_engine::ALL_CHANNELS);
      m_fm_pos -= 171;
    }
    m_fm.clock(fm_engine::ALL_CHANNELS);
    m_pcm.clock(ymfm::pcm_engine::ALL_CHANNELS);

    fm_engine::output_data fm;
    m_fm.output(fm.clear(), 0, 32767, fm_engine::ALL_CHANNELS & ~fm_mask);
    ymfm::pcm_engine::output_data wave;
    m_pcm.output(wave.clear(), ymfm::pcm_engine::ALL_CHANNELS & ~wave_mask);

    /* the wave part is 3dB louder against the FM than ymfm assumes (see libvgm): 0x5a8 / 0x400 */
    wave.data[0] = (wave.data[0] * 0x5a8) >> 10;
    wave.data[1] = (wave.data[1] * 0x5a8) >> 10;

    /* only DO2, the mixed output, is rendered: channels sent to DO0/DO1 are not heard */
    out[OPL4_FM_L] = (fm.data[0] * scale[m_pcm.regs().mix_fm_l()]) >> 11;
    out[OPL4_FM_R] = (fm.data[1] * scale[m_pcm.regs().mix_fm_r()]) >> 11;
    out[OPL4_WAVE_L] = (wave.data[0] * scale[m_pcm.regs().mix_pcm_l()]) >> 11;
    out[OPL4_WAVE_R] = (wave.data[1] * scale[m_pcm.regs().mix_pcm_r()]) >> 11;

    if (m_load_remaining > 0)
      m_load_remaining--;
  }

  /* the engine always creates its 36 operators; channel c uses c%3 + 6*(c/3) and the one 3 further */
  int envelope(int c) const { return m_fm.debug_operator(c % 3 + 6 * (c / 3) + 3)->debug_eg_attenuation(); }

  int waveEnvelope(int c) const { return m_pcm.channel_attenuation(c); }

  void voices(float *out, uint32_t fm_mask, uint32_t wave_mask) {
    static const int16_t scale[8] = {0x7fa, 0x5a4, 0x3fd, 0x2d2, 0x1fe, 0x169, 0xff, 0};
    const float k = 1.0f / (2048 * OUTPUT_DIV), kw = k * 0x5a8 / 0x400;
    const float fl = scale[m_pcm.regs().mix_fm_l()] * k, fr = scale[m_pcm.regs().mix_fm_r()] * k;
    const float wl = scale[m_pcm.regs().mix_pcm_l()] * kw, wr = scale[m_pcm.regs().mix_pcm_r()] * kw;
    std::memset(out, 0, sizeof(float) * OPL4_VOICES * 2);
    for (int c = 0; c < 18; c++, out += 2) {
      if (fm_mask >> c & 1)
        continue;
      fm_engine::output_data v;
      m_fm.output(v.clear(), 0, 32767, 1u << c);
      out[0] = v.data[0] * fl;
      out[1] = v.data[1] * fr;
    }
    for (int c = 0; c < 24; c++, out += 2) {
      if (wave_mask >> c & 1)
        continue;
      ymfm::pcm_engine::output_data v;
      m_pcm.output(v.clear(), 1u << c);
      out[0] = v.data[0] * wl;
      out[1] = v.data[1] * wr;
    }
  }
};

struct Impl {
  Bus bus;
  std::unique_ptr<Chip> chip;   /* created once: the audio thread may be using it during a reset */
  std::vector<uint8_t> fresh;   /* its state when new */
  uint32_t rate;
  uint32_t pos; /* position between prev and next, in 1/rate */
  int32_t prev[4], next[4];

  explicit Impl(uint32_t r) : chip(new Chip(bus)), rate(r ? r : CHIP_RATE) {
    chip->reset();
    ymfm::ymfm_saved_state st(fresh, true);
    chip->save_restore(st);
    reset();
  }

  void reset() {
    bus.reset();
    /* back to the state of a new chip: ymfm's own reset leaves some counters running */
    ymfm::ymfm_saved_state st(fresh, false);
    chip->save_restore(st);
    chip->invalidate_caches();
    pos = 0;
    std::memset(prev, 0, sizeof(prev));
    std::memset(next, 0, sizeof(next));
  }

  void step(OPL4 *o) {
    std::memcpy(prev, next, sizeof(prev));
    chip->split(next, o->fm_mask, o->wave_mask);
    bus.clock(CLOCKS_PER_SAMPLE);
  }

  void save_restore(ymfm::ymfm_saved_state &st) {
    st.save_restore(pos);
    st.save_restore(prev);
    st.save_restore(next);
    st.save_restore(bus.timer);
    chip->save_restore(st);
  }
};

inline Impl *impl(OPL4 *o) { return static_cast<Impl *>(o->impl); }

inline int16_t clip16(int32_t v) { return (int16_t)(v < -32768 ? -32768 : v > 32767 ? 32767 : v); }

void put32(uint8_t *p, uint32_t v) {
  for (int i = 0; i < 4; i++)
    p[i] = (uint8_t)(v >> (8 * i));
}
uint32_t get32(const uint8_t *p) {
  return p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

} // namespace

extern "C" {

OPL4 *OPL4_new(uint32_t rate) {
  OPL4 *o = new (std::nothrow) OPL4();
  if (!o)
    return NULL;
  try {
    o->impl = new Impl(rate);
  } catch (...) {
    delete o;
    return NULL;
  }
  return o;
}

void OPL4_delete(OPL4 *o) {
  if (o) {
    delete impl(o);
    delete o;
  }
}

void OPL4_reset(OPL4 *o) {
  impl(o)->reset();
  o->active = 0;
  o->wave_adr = 0;
  o->fm_adr = 0;
  std::memset(o->fm_reg, 0, sizeof(o->fm_reg));
  std::memset(o->wave_reg, 0, sizeof(o->wave_reg));
  std::memset(o->ch_out, 0, sizeof(o->ch_out));
}

void OPL4_voices(OPL4 *o, float *out) { impl(o)->chip->voices(out, o->fm_mask, o->wave_mask); }

int OPL4_wave_envelope(const OPL4 *o, int channel) {
  return static_cast<const Impl *>(o->impl)->chip->waveEnvelope(channel);
}

int OPL4_read_sample(OPL4 *o, int number, int16_t *out, int max, int *loop) {
  Bus &bus = impl(o)->bus;
  const auto byte = [&bus](uint32_t a) -> uint32_t { return bus.ymfm_external_read(ymfm::ACCESS_PCM, a); };
  const uint32_t bank = o->wave_reg[2] >> 2 & 7;
  const uint32_t head = number >= 384 && bank ? bank * 0x80000 + (number - 384) * 12 : number * 12;
  const uint32_t format = byte(head) >> 6, base = (byte(head) & 63) << 16 | byte(head + 1) << 8 | byte(head + 2);
  const int start = (int)(byte(head + 3) << 8 | byte(head + 4)), length = 0x10000 - (int)(byte(head + 5) << 8 | byte(head + 6));
  if (loop)
    *loop = start;
  for (int i = 0; out && i < length && i < max; i++) {
    uint32_t v;
    if (format == 0) {
      v = byte(base + i) << 8;
    } else if (format == 1) {
      const uint32_t a = base + i / 2 * 3;
      v = i & 1 ? byte(a + 2) << 8 | (byte(a + 1) & 0xf0) : byte(a) << 8 | (byte(a + 1) << 4 & 0xf0);
    } else {
      v = byte(base + i * 2) << 8 | byte(base + i * 2 + 1);
    }
    out[i] = (int16_t)v;
  }
  return length;
}

int OPL4_fm_envelope(const OPL4 *o, int channel) { return static_cast<const Impl *>(o->impl)->chip->envelope(channel); }

int OPL4_set_rom(OPL4 *o, const uint8_t *data, uint32_t size) {
  if (!data || !size) {
    std::vector<uint8_t>().swap(impl(o)->bus.rom);
    return 0;
  }
  try {
    impl(o)->bus.rom.assign(data, data + std::min<uint32_t>(size, OPL4_ROM_SIZE));
  } catch (...) {
    return 1;
  }
  return 0;
}

void OPL4_load(OPL4 *o, int ram, uint32_t start, const uint8_t *data, uint32_t size) {
  Bus &bus = impl(o)->bus;
  if (start >= OPL4_ROM_SIZE)
    return;
  size = std::min<uint32_t>(size, OPL4_ROM_SIZE - start);
  if (ram) {
    std::copy(data, data + size, bus.ram.begin() + start);
    bus.ram_used = std::max(bus.ram_used, start + size);
    return;
  }
  try {
    if (bus.rom.size() < start + size)
      bus.rom.resize(start + size, 0);
    std::copy(data, data + size, bus.rom.begin() + start);
  } catch (...) {
  }
}

int OPL4_has_rom(const OPL4 *o) { return !static_cast<const Impl *>(o->impl)->bus.rom.empty(); }

int OPL4_copy_rom(OPL4 *to, const OPL4 *from) {
  const std::vector<uint8_t> &rom = static_cast<const Impl *>(from->impl)->bus.rom;
  return OPL4_set_rom(to, rom.data(), (uint32_t)rom.size());
}

void OPL4_writeIO(OPL4 *o, uint32_t port, uint32_t data) {
  port &= 0xff;
  data &= 0xff;
  switch (port) {
  case 0xC4:
  case 0xC6:
    o->fm_adr = (port == 0xC6 ? 0x100 : 0) | data;
    impl(o)->chip->write(port - 0xC4, (uint8_t)data);
    break;
  case 0xC5:
  case 0xC7:
    o->fm_reg[o->fm_adr] = (uint8_t)data;
    impl(o)->chip->write(port - 0xC4, (uint8_t)data);
    break;
  case 0x7E:
    o->wave_adr = (uint8_t)data;
    impl(o)->chip->write(4, (uint8_t)data);
    break;
  case 0x7F:
    o->wave_reg[o->wave_adr] = (uint8_t)data;
    impl(o)->chip->write(5, (uint8_t)data);
    break;
  default:
    return;
  }
  o->active = 1;
}

uint32_t OPL4_readIO(OPL4 *o, uint32_t port) {
  port &= 0xff;
  if (port == 0xC4 || port == 0xC6)
    return impl(o)->chip->read(0);
  if (port == 0x7F)
    return impl(o)->chip->read(5);
  return 0xff;
}

void OPL4_calc(OPL4 *o) {
  Impl *p = impl(o);
  int32_t v[4];
  if (!o->active)
    return;
  if (p->rate == CHIP_RATE) {
    p->step(o);
    std::memcpy(v, p->next, sizeof(v));
  } else {
    p->pos += CHIP_RATE;
    while (p->pos >= p->rate) {
      p->pos -= p->rate;
      p->step(o);
    }
    for (int i = 0; i < 4; i++)
      v[i] = p->prev[i] + (int32_t)((int64_t)(p->next[i] - p->prev[i]) * p->pos / p->rate);
  }
  for (int i = 0; i < 4; i++)
    o->ch_out[i] = clip16(v[i]) / OUTPUT_DIV;
}

/* [size of what follows][ram_used][chip size][wave_adr][fm_adr][ch_out][fm_reg][wave_reg][chip][ram]
   An idle chip only stores a zero size. */
static const uint32_t STATE_HEAD = 20 + 8 + 512 + 256;

int OPL4_save_state(OPL4 *o, uint8_t *out) {
  Impl *p = impl(o);
  if (!o->active) {
    if (out)
      put32(out, 0);
    return 4;
  }
  std::vector<uint8_t> buf;
  ymfm::ymfm_saved_state st(buf, true);
  p->save_restore(st);
  const uint32_t n = (uint32_t)buf.size(), used = p->bus.ram_used;
  if (out) {
    put32(out, STATE_HEAD - 4 + n + used);
    put32(out + 4, used);
    put32(out + 8, n);
    put32(out + 12, o->wave_adr);
    put32(out + 16, o->fm_adr);
    std::memcpy(out + 20, o->ch_out, 8);
    std::memcpy(out + 28, o->fm_reg, 512);
    std::memcpy(out + 540, o->wave_reg, 256);
    std::copy(buf.begin(), buf.end(), out + STATE_HEAD);
    std::copy(p->bus.ram.begin(), p->bus.ram.begin() + used, out + STATE_HEAD + n);
  }
  return (int)(STATE_HEAD + n + used);
}

int OPL4_load_state(OPL4 *o, const uint8_t *in, int size) {
  Impl *p = impl(o);
  if (size < 4)
    return 0;
  OPL4_reset(o);
  if (get32(in) == 0)
    return 4;
  if ((uint32_t)size < STATE_HEAD)
    return size;
  const uint32_t used = get32(in + 4), n = get32(in + 8);
  if (used > OPL4_RAM_SIZE || n > 0x100000 || (uint32_t)size < STATE_HEAD + n + used)
    return size;
  std::vector<uint8_t> buf(in + STATE_HEAD, in + STATE_HEAD + n);
  ymfm::ymfm_saved_state st(buf, false);
  p->save_restore(st);
  p->chip->invalidate_caches();
  std::copy(in + STATE_HEAD + n, in + STATE_HEAD + n + used, p->bus.ram.begin());
  p->bus.ram_used = used;
  o->wave_adr = (uint8_t)get32(in + 12);
  o->fm_adr = get32(in + 16) & 0x1ff;
  std::memcpy(o->ch_out, in + 20, 8);
  std::memcpy(o->fm_reg, in + 28, 512);
  std::memcpy(o->wave_reg, in + 540, 256);
  o->active = 1;
  return (int)(STATE_HEAD + n + used);
}

} // extern "C"
