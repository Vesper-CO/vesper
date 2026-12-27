//! The phone's sound: the microphone feeds 48 kHz mono samples to the mic
//! thread, the speakers pull from the mixer. cpal's streams live on a thread
//! of their own, as they aren't `Send` everywhere. The microphone is open only
//! while the player talks (and a little after), once the phone allowed it.
use crate::mix::{Mixer, Resampler};
use crate::net::{HANG_UP, Shared};
use crate::opus::SAMPLE_RATE;
use crate::phone::{self, Allowed};
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{SampleFormat, SizedSample, Stream, StreamConfig, StreamError, SupportedStreamConfig};
use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

/// The microphone closes this long after the last word, so the next one doesn't wait for it.
const MIC_LINGER: Duration = Duration::from_secs(20);
/// A device that didn't open is tried again after this long.
const TRY_AGAIN: Duration = Duration::from_secs(5);

/// Microphone samples waiting for the mic thread; a second at most.
#[derive(Default)]
pub struct MicQueue {
    pub samples: Mutex<VecDeque<f32>>,
    pub ready: Condvar,
}

impl MicQueue {
    pub fn push(&self, samples: &[f32]) {
        let mut q = self.samples.lock().unwrap();
        q.extend(samples);
        let excess = q.len().saturating_sub(SAMPLE_RATE as usize);
        q.drain(..excess);
        drop(q);
        self.ready.notify_one();
    }
}

/// A device nothing has needed yet.
pub const NOT_OPEN: &str = "not open";

/// What opened, for the HUD and `/vc status`.
#[derive(Clone, Debug)]
pub struct Devices {
    pub input: Result<String, String>,
    pub output: Result<String, String>,
}

impl Default for Devices {
    fn default() -> Self {
        Self { input: Err(NOT_OPEN.into()), output: Err(NOT_OPEN.into()) }
    }
}

pub struct AudioIo {
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

impl AudioIo {
    pub fn start(shared: Arc<Shared>, mixer: Arc<Mutex<Mixer>>, mic: Arc<MicQueue>, devices: Arc<Mutex<Devices>>) -> Self {
        let stop = Arc::new(AtomicBool::new(false));
        let flag = stop.clone();
        let thread = std::thread::Builder::new()
            .name("voicechat-audio".into())
            .spawn(move || {
                let host = cpal::default_host();
                let (mut output, mut input) = (Side::default(), Side::default());
                let mut last_word: Option<Instant> = None;
                while !flag.load(Ordering::Relaxed) && shared.alive(HANG_UP) {
                    if let Some(info) = output.keep_open(|gone| open_output(&host, mixer.clone(), gone)) {
                        devices.lock().unwrap().output = info;
                    }
                    if shared.wants_mic() {
                        last_word = Some(Instant::now());
                    }
                    let wanted = last_word.is_some_and(|at| at.elapsed() < MIC_LINGER);
                    phone::want_mic(wanted);
                    let tried = match phone::allowed() {
                        _ if !wanted => {
                            input.close();
                            Some(Err(NOT_OPEN.into()))
                        }
                        Allowed::Yes => input.keep_open(|gone| open_input(&host, mic.clone(), gone)),
                        Allowed::No => Some(Err("turn it on for Vesper in your phone's settings".into())),
                        Allowed::Unknown => None,
                    };
                    if let Some(info) = tried {
                        devices.lock().unwrap().input = info;
                    }
                    std::thread::sleep(Duration::from_millis(50));
                }
                phone::want_mic(false);
                if !shared.alive(HANG_UP) {
                    // Turned off in the game's Mods screen: the buttons go too.
                    phone::show(false, false, false);
                }
                drop((input, output));
                *devices.lock().unwrap() = Devices::default();
            })
            .ok();
        Self { stop, thread }
    }

    /// Whether the devices closed by themselves, as the game stopped ticking.
    pub fn closed(&self) -> bool {
        self.thread.as_ref().is_some_and(JoinHandle::is_finished)
    }
}

/// A stream's errors: one whose device went away (headphones plugged in or out) is opened again.
fn lost(gone: &Arc<AtomicBool>) -> impl FnMut(StreamError) + Send + 'static {
    let gone = gone.clone();
    move |e| {
        if matches!(e, StreamError::DeviceNotAvailable) {
            gone.store(true, Ordering::Relaxed);
        }
    }
}

/// One of the two streams: open, or waiting to be tried again.
#[derive(Default)]
struct Side {
    stream: Option<Stream>,
    gone: Arc<AtomicBool>,
    next_try: Option<Instant>,
}

impl Side {
    /// Opens the stream if it isn't, and it's time to; what came of it, if it was tried.
    fn keep_open(&mut self, open: impl FnOnce(&Arc<AtomicBool>) -> Result<(Stream, String), String>) -> Option<Result<String, String>> {
        if self.gone.swap(false, Ordering::Relaxed) {
            self.stream = None;
        }
        if self.stream.is_some() || self.next_try.is_some_and(|at| Instant::now() < at) {
            return None;
        }
        Some(match open(&self.gone) {
            Ok((stream, name)) => {
                (self.stream, self.next_try) = (Some(stream), None);
                Ok(name)
            }
            Err(e) => {
                self.next_try = Some(Instant::now() + TRY_AGAIN);
                Err(e)
            }
        })
    }

    fn close(&mut self) {
        (self.stream, self.next_try) = (None, None);
    }
}

impl Drop for AudioIo {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }
}

/// The device's config at 48 kHz when it has one, else its own rate; `channels` of them or the nearest to it.
fn choose(
    configs: Vec<cpal::SupportedStreamConfigRange>,
    default: Option<SupportedStreamConfig>,
    channels: u16,
) -> Option<SupportedStreamConfig> {
    let usable = |f: SampleFormat| matches!(f, SampleFormat::F32 | SampleFormat::I16 | SampleFormat::I32 | SampleFormat::U16);
    let at_48k = |c: &cpal::SupportedStreamConfigRange| {
        c.min_sample_rate().0 <= SAMPLE_RATE && SAMPLE_RATE <= c.max_sample_rate().0 && usable(c.sample_format())
    };
    let mut best: Vec<_> = configs.into_iter().filter(at_48k).collect();
    best.sort_by_key(|c| (c.channels().abs_diff(channels), c.sample_format() != SampleFormat::F32));
    best.into_iter()
        .next()
        .map(|c| c.with_sample_rate(cpal::SampleRate(SAMPLE_RATE)))
        .or(default.filter(|d| usable(d.sample_format())))
}

fn open_output(host: &cpal::Host, mixer: Arc<Mutex<Mixer>>, gone: &Arc<AtomicBool>) -> Result<(Stream, String), String> {
    let device = host.default_output_device().ok_or("no speakers")?;
    let name = device.name().unwrap_or_else(|_| "speakers".into());
    let configs = device.supported_output_configs().map(|c| c.collect()).unwrap_or_default();
    let supported = choose(configs, device.default_output_config().ok(), 2).ok_or("no usable speaker format")?;
    let config: StreamConfig = supported.config();
    let stream = match supported.sample_format() {
        SampleFormat::F32 => output::<f32>(&device, &config, mixer, gone, |v| v),
        SampleFormat::I16 => output::<i16>(&device, &config, mixer, gone, |v| (v * 32767.0) as i16),
        SampleFormat::I32 => output::<i32>(&device, &config, mixer, gone, |v| (v as f64 * 2147483647.0) as i32),
        SampleFormat::U16 => output::<u16>(&device, &config, mixer, gone, |v| ((v + 1.0) * 32767.5) as u16),
        _ => return Err("no usable speaker format".into()),
    }?;
    stream.play().map_err(|e| e.to_string())?;
    Ok((stream, name))
}

fn output<T: SizedSample + Send + 'static>(
    device: &cpal::Device,
    config: &StreamConfig,
    mixer: Arc<Mutex<Mixer>>,
    gone: &Arc<AtomicBool>,
    convert: fn(f32) -> T,
) -> Result<Stream, String> {
    let channels = config.channels as usize;
    let rate = config.sample_rate.0;
    device
        .build_output_stream(
            config,
            move |data: &mut [T], _| {
                let mut m = mixer.lock().unwrap();
                for frame in data.chunks_mut(channels) {
                    let [l, r] = m.sample(rate);
                    match frame.len() {
                        1 => frame[0] = convert((l + r) * 0.5),
                        _ => {
                            frame[0] = convert(l);
                            frame[1] = convert(r);
                            for s in &mut frame[2..] {
                                *s = convert(0.0);
                            }
                        }
                    }
                }
            },
            lost(gone),
            None,
        )
        .map_err(|e| e.to_string())
}

fn open_input(host: &cpal::Host, mic: Arc<MicQueue>, gone: &Arc<AtomicBool>) -> Result<(Stream, String), String> {
    let device = host.default_input_device().ok_or("no microphone")?;
    let name = device.name().unwrap_or_else(|_| "microphone".into());
    let configs = device.supported_input_configs().map(|c| c.collect()).unwrap_or_default();
    let supported = choose(configs, device.default_input_config().ok(), 1).ok_or("no usable microphone format")?;
    let config: StreamConfig = supported.config();
    let stream = match supported.sample_format() {
        SampleFormat::F32 => input::<f32>(&device, &config, mic, gone, |v| v),
        SampleFormat::I16 => input::<i16>(&device, &config, mic, gone, |v| v as f32 / 32768.0),
        SampleFormat::I32 => input::<i32>(&device, &config, mic, gone, |v| (v as f64 / 2147483648.0) as f32),
        SampleFormat::U16 => input::<u16>(&device, &config, mic, gone, |v| v as f32 / 32768.0 - 1.0),
        _ => return Err("no usable microphone format".into()),
    }?;
    stream.play().map_err(|e| e.to_string())?;
    Ok((stream, name))
}

fn input<T: SizedSample + Send + 'static>(
    device: &cpal::Device,
    config: &StreamConfig,
    mic: Arc<MicQueue>,
    gone: &Arc<AtomicBool>,
    convert: fn(T) -> f32,
) -> Result<Stream, String> {
    let channels = config.channels as usize;
    let mut resampler = Resampler::new(config.sample_rate.0);
    let mut mono = Vec::new();
    device
        .build_input_stream(
            config,
            move |data: &[T], _| {
                mono.clear();
                for frame in data.chunks(channels) {
                    let sum: f32 = frame.iter().map(|s| convert(*s)).sum();
                    resampler.push(sum / frame.len() as f32, &mut mono);
                }
                mic.push(&mono);
            },
            lost(gone),
            None,
        )
        .map_err(|e| e.to_string())
}
