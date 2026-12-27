//! Opus: 48 kHz mono, 20 ms frames, as Simple Voice Chat codes them.
use rusty_opus::{Application, OpusDecoder, OpusEncoder};

pub const SAMPLE_RATE: u32 = 48_000;
pub const FRAME: usize = 960;

pub const APPLICATION_VOIP: i32 = 2048;
pub const APPLICATION_AUDIO: i32 = 2049;
pub const APPLICATION_RESTRICTED_LOWDELAY: i32 = 2051;

/// 0 (fastest) to 10: enough for a voice, and easy on a phone.
const COMPLEXITY: i32 = 5;

pub struct Encoder {
    raw: OpusEncoder,
    application: i32,
    max_bytes: usize,
}

fn encoder(application: i32) -> Result<OpusEncoder, String> {
    let kind = match application {
        APPLICATION_AUDIO => Application::Audio,
        APPLICATION_RESTRICTED_LOWDELAY => Application::RestrictedLowDelay,
        _ => Application::Voip,
    };
    let mut raw = OpusEncoder::new(SAMPLE_RATE as i32, 1, kind).map_err(|e| format!("no Opus encoder: {e}"))?;
    raw.complexity = COMPLEXITY;
    Ok(raw)
}

impl Encoder {
    /// `max_bytes`: the server's MTU, Opus's 1275 at most.
    pub fn new(application: i32, max_bytes: usize) -> Result<Self, String> {
        Ok(Self { raw: encoder(application)?, application, max_bytes: max_bytes.clamp(64, 1275) })
    }

    pub fn encode(&mut self, frame: &[i16; FRAME]) -> Result<Vec<u8>, String> {
        let pcm = frame.map(|s| f32::from(s) / 32768.0);
        let mut out = vec![0u8; self.max_bytes];
        let n = self.raw.encode(&pcm, FRAME, &mut out).map_err(|e| format!("Opus: {e}"))?;
        out.truncate(n);
        Ok(out)
    }

    pub fn reset(&mut self) {
        if let Ok(raw) = encoder(self.application) {
            self.raw = raw;
        }
    }
}

pub struct Decoder {
    raw: OpusDecoder,
}

impl Decoder {
    pub fn new() -> Result<Self, String> {
        let raw = OpusDecoder::new(SAMPLE_RATE as i32, 1).map_err(|e| format!("no Opus decoder: {e}"))?;
        Ok(Self { raw })
    }

    /// A frame from `packet`; None conceals a lost one, and `fec` rebuilds
    /// the lost frame before `packet` from the redundancy in it.
    pub fn decode(&mut self, packet: Option<&[u8]>, fec: bool) -> Vec<i16> {
        let mut pcm = [0f32; FRAME];
        let done = match packet {
            Some(p) if fec => self.raw.decode_fec(p, FRAME, &mut pcm),
            Some(p) => self.raw.decode(p, FRAME, &mut pcm),
            None => self.raw.decode(&[], FRAME, &mut pcm),
        };
        // Silence for a packet that doesn't read.
        let n = done.unwrap_or(0).min(FRAME);
        pcm[n..].fill(0.0);
        pcm.iter().map(|s| (s * 32767.0).clamp(-32768.0, 32767.0) as i16).collect()
    }

    pub fn reset(&mut self) {
        if let Ok(new) = Self::new() {
            *self = new;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tone(f: usize) -> [i16; FRAME] {
        std::array::from_fn(|i| {
            let t = (f * FRAME + i) as f32 / SAMPLE_RATE as f32;
            ((t * 440.0 * std::f32::consts::TAU).sin() * 8000.0) as i16
        })
    }

    fn peak(pcm: &[i16]) -> u16 {
        pcm.iter().map(|s| s.unsigned_abs()).max().unwrap()
    }

    #[test]
    fn a_tone_survives_encoding() {
        for application in [APPLICATION_VOIP, APPLICATION_AUDIO, APPLICATION_RESTRICTED_LOWDELAY] {
            let mut enc = Encoder::new(application, 1275).unwrap();
            let mut dec = Decoder::new().unwrap();
            let mut last = Vec::new();
            for f in 0..10 {
                let packet = enc.encode(&tone(f)).unwrap();
                assert!(!packet.is_empty() && packet.len() <= 1275);
                last = dec.decode(Some(&packet), false);
            }
            assert!((4000..16000).contains(&peak(&last)), "{application}: peak {}", peak(&last));
            assert_eq!(dec.decode(None, false).len(), FRAME);
            // The next talk starts afresh.
            enc.reset();
            dec.reset();
            let packet = enc.encode(&tone(0)).unwrap();
            assert_eq!(dec.decode(Some(&packet), false).len(), FRAME);
        }
    }

    #[test]
    fn a_small_mtu_and_bad_packets_are_no_trouble() {
        let mut enc = Encoder::new(APPLICATION_VOIP, 64).unwrap();
        let mut dec = Decoder::new().unwrap();
        for f in 0..10 {
            assert!(enc.encode(&tone(f)).unwrap().len() <= 64);
        }
        for bad in [&[0xFF, 0x03][..], &[0x7B], &[1, 2, 3, 4, 5, 6, 7, 8, 9]] {
            for fec in [false, true] {
                assert_eq!(dec.decode(Some(bad), fec).len(), FRAME);
            }
        }
    }
}
