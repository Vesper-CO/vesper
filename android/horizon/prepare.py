"""Readies a Horizon checkout for Vesper for Android's build. Run it from the checkout:

    python3 prepare.py WINIT_SRC

WINIT_SRC is winit 0.30.13 from cargo's registry (after `cargo fetch`). The script
1. keeps Horizon's desktop-only code off Android (hidapi, the launcher's holder) and lets its guest
   stack check measure Android's threads,
2. hands the game its command line (an app's library has none), tells the touch controls
   what the crosshair is on, and has Horizon read the app's game controller as its pad,
3. copies winit into third_party/winit with Vesper's Android changes and patches the workspace to it,
4. adds Vesper's crates (vesper-horizon-android, the .so the app loads, and vesper-android-glue).
Each step is skipped when the checkout already has it. The iOS build has its own prepare.py
(ios/horizon); the two don't share a checkout.
"""
import os
import re
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))


def edit(path, fn):
    s = open(path, encoding='utf-8').read()
    t = fn(s)
    if t == s:
        print('unchanged:', path)
        return
    open(path, 'w', encoding='utf-8', newline='\n').write(t)
    print('edited:', path)


def rep(s, a, b):
    """Replace a with b once; fine if b is already there."""
    # An insertion (b keeps a) that Horizon already has: a is still found, inside b.
    if a in b and b in s:
        return s
    if a not in s:
        assert b in s, 'not found: ' + a[:100]
        return s
    return s.replace(a, b, 1)


# Shader pack and typing fixes shared with the iPhone build.
sys.path.insert(0, os.path.join(HERE, '..', '..', 'ios', 'horizon'))
import phone_shaders  # noqa: E402
phone_shaders.apply(edit, rep)
import phone_typing  # noqa: E402
phone_typing.apply(edit, rep)
import phone_hotbar  # noqa: E402
phone_hotbar.apply(edit, rep, 'vesper_android_glue', 'android')
import phone_sticks  # noqa: E402
phone_sticks.apply(edit, rep)
import phone_net  # noqa: E402
phone_net.apply()

# ---------- 1. Horizon's desktop-only code ----------

# horizon-dualsense: hidapi's build script takes aarch64-linux-android for Linux and wants libudev.
# Horizon keeps hidapi off iOS; Android goes the same way (no DualSense over USB HID on a phone).
def no_hid(s):
    if 'target_os = "android"' in s:
        return s
    return s.replace('target_os = "ios"', 'any(target_os = "ios", target_os = "android")')


# Horizon 0.2.110 keeps most of the Xbox pad's HID code off iOS but not these three: gate them as the rest,
# before the iOS gates below take in Android.
def xbox(s):
    if '#[cfg(not(windows))]\nfn write_bluetooth(' not in s:
        return s
    s = rep(s, '#[cfg(not(windows))]\nfn write_bluetooth(', '#[cfg(not(any(windows, target_os = "ios")))]\nfn write_bluetooth(')
    s = rep(s, '\nfn log_open(', '\n#[cfg(not(target_os = "ios"))]\nfn log_open(')
    s = rep(s, '\nfn is_sonys_dualshock(', '\n#[cfg(not(target_os = "ios"))]\nfn is_sonys_dualshock(')
    return s


if os.path.exists('crates/horizon-dualsense/src/xbox/device.rs'):
    edit('crates/horizon-dualsense/src/xbox/device.rs', xbox)

for root, _, files in os.walk('crates/horizon-dualsense'):
    for f in files:
        if f.endswith(('.rs', '.toml')):
            p = os.path.join(root, f)
            if 'target_os = "ios"' in open(p, encoding='utf-8').read():
                edit(p, no_hid)

# The launcher's holder exists only on desktops (Linux, macOS, Windows). Older Horizon enters and
# acquires it on every OS; newer Horizon does it only on the desktops, as here.
DESKTOP = '#[cfg(any(target_os = "linux", target_os = "macos", windows))]'


def entry(s):
    s = rep(s, '    horizon_mod_package::holder::enter();\n',
            '    ' + DESKTOP + '\n    horizon_mod_package::holder::enter();\n')
    s = rep(s, '    let capture = horizon_mod_package::holder::acquire(&launch);\n',
            '    ' + DESKTOP + '\n    let capture = horizon_mod_package::holder::acquire(&launch);\n'
            '    #[cfg(not(any(target_os = "linux", target_os = "macos", windows)))]\n    let capture = None;\n')
    # An Android app's library has no command line (Rust's std reads it only in an executable's
    # main): Vesper's app hands the game its arguments (vesper-android-glue).
    s = rep(s, '        command.args(std::env::args_os().skip(1));\n',
            '        #[cfg(not(target_os = "android"))]\n'
            '        command.args(std::env::args_os().skip(1));\n'
            '        // Vesper: the arguments Vesper\'s app gave the game.\n'
            '        #[cfg(target_os = "android")]\n'
            '        command.args(vesper_android_glue::args());\n')
    return s


def game_lib(s):
    return rep(s, '    let startup = horizon_client::entry::prepare();\n    std::hint::black_box(&horizon_mod_package::holder::CAPABILITY);\n',
               '    let startup = horizon_client::entry::prepare();\n    ' + DESKTOP + '\n    std::hint::black_box(&horizon_mod_package::holder::CAPABILITY);\n')


edit('crates/horizon-client/src/entry.rs', entry)
edit('crates/horizon-game/src/lib.rs', game_lib)

HOLDER = 'all(feature = "runtime-process", any(target_os = "linux", target_os = "macos", windows))'


def leases(s):
    a = '    let units = crate::holder::lease_paths(executable, selection, data, directory)?;\n'
    if a not in s or 'Vesper: no holder' in s:
        return s
    return s.replace(a, '    #[cfg(not(' + HOLDER + '))]\n'
                        '    let units: Vec<(std::path::PathBuf, ())> = {\n'
                        '        // Vesper: no holder off the desktops, so nothing to lease.\n'
                        '        let _ = (executable, selection, data, directory);\n'
                        '        Vec::new()\n'
                        '    };\n'
                        '    #[cfg(' + HOLDER + ')]\n' + a, 1)


if os.path.exists('crates/horizon-mod-package/src/runtime_leases.rs'):
    edit('crates/horizon-mod-package/src/runtime_leases.rs', leases)


# Horizon's guest stack check knows Linux, Apple and Windows, and refuses anything else. On Android
# the game's thread runs on the stack vesper-horizon-android maps for it (its bounds are in
# VESPER_STACK), which bionic doesn't know about; other threads are measured like Linux's.
GUARD = 'any(target_os = "linux", target_vendor = "apple", windows)'
ANDROID_CHECK = r"""    // Vesper: Android. The game's thread is on the stack vesper-horizon-android mapped for it.
    #[cfg(target_os = "android")]
    {
        let anchor = 0u8;
        let anchor = std::hint::black_box(&raw const anchor).addr();
        let start = VESPER_STACK[0].load(std::sync::atomic::Ordering::Acquire);
        let end = VESPER_STACK[1].load(std::sync::atomic::Ordering::Acquire);
        if (start..end).contains(&anchor) {
            return if anchor - start >= REQUIRED {
                Ok(())
            } else {
                too_small(anchor - start, "the stack Vesper mapped, below this frame")
            };
        }
        let mut attr = std::mem::MaybeUninit::<libc::pthread_attr_t>::uninit();
        // SAFETY: pthread_self is live and attr is writable. Destroy only on success.
        unsafe {
            if libc::pthread_getattr_np(libc::pthread_self(), attr.as_mut_ptr()) != 0 {
                return refuse(format!(
                    "cannot inspect the calling thread stack: pthread_getattr_np failed; needs {} KiB",
                    REQUIRED / 1024
                ));
            }
            let mut attr = attr.assume_init();
            let mut size = 0;
            let result = libc::pthread_attr_getstacksize(&attr, &mut size);
            libc::pthread_attr_destroy(&mut attr);
            if result != 0 {
                return refuse(format!(
                    "cannot inspect the calling thread stack: pthread_attr_getstacksize failed; needs {} KiB",
                    REQUIRED / 1024
                ));
            }
            if size < REQUIRED {
                return too_small(size, "pthread_getattr_np");
            }
        }
    }
"""


def guest_stack(s):
    if 'Vesper: Android' in s:
        return s
    s = s.replace(GUARD, 'any(target_os = "linux", target_os = "android", target_vendor = "apple", windows)')
    s = rep(s, 'pub use constants::{GUEST_STACK_BYTES, HOST_HEADROOM};\n',
            'pub use constants::{GUEST_STACK_BYTES, HOST_HEADROOM};\n\n'
            '/// Vesper: the game thread\'s stack on Android (start, end), which vesper-horizon-android maps.\n'
            '#[cfg(target_os = "android")]\n'
            'pub static VESPER_STACK: [std::sync::atomic::AtomicUsize; 2] =\n'
            '    [std::sync::atomic::AtomicUsize::new(0), std::sync::atomic::AtomicUsize::new(0)];\n')
    return rep(s, '    #[cfg(target_os = "linux")]\n    {\n        // SAFETY: gettid only reads',
               ANDROID_CHECK + '    #[cfg(target_os = "linux")]\n    {\n        // SAFETY: gettid only reads')


edit('crates/horizon-guest-stack/src/lib.rs', guest_stack)


# File locks: Rust's std has none on Android (File::try_lock fails there), and only one game runs
# at a time on a phone. The world's session.lock and the log folder's .lock count as held.
def save_lock(s):
    if 'no file locks' in s:
        return s
    # Horizon's own try_lock: an fcntl lock on Linux, std's elsewhere.
    return rep(s, """#[cfg(not(target_os = "linux"))]
fn try_lock(file: &fs::File) -> std::result::Result<(), fs::TryLockError> {
    file.try_lock()
}""", """#[cfg(not(target_os = "linux"))]
fn try_lock(file: &fs::File) -> std::result::Result<(), fs::TryLockError> {
    let locked = file.try_lock();
    // Vesper: Android's std has no file locks; one game runs at a time there.
    #[cfg(target_os = "android")]
    let locked = match locked {
        Err(fs::TryLockError::Error(_)) => Ok(()),
        other => other,
    };
    locked
}""")


edit('crates/horizon-world/src/session_lock.rs', save_lock)
edit('crates/horizon-client-render/src/logging.rs', lambda s: s if 'no file locks' in s else rep(s, """        Err(fs::TryLockError::Error(e)) => return Err(e),
    }
    let mut file = OpenOptions::new()""",
"""        // Vesper: Android's std has no file locks; one game runs at a time there.
        #[cfg(target_os = "android")]
        Err(fs::TryLockError::Error(_)) => {}
        #[cfg(not(target_os = "android"))]
        Err(fs::TryLockError::Error(e)) => return Err(e),
    }
    let mut file = OpenOptions::new()"""))


# ---------- 2. What the crosshair is on, for the touch controls ----------
# A tap attacks a mob and uses or places on a block, as on phone Minecraft (the same as iOS).
# The PvP & HUD widgets start in the middle of the screen, a little apart, instead of in the
# corners: on a phone the top corners sit under the notch and the top buttons, where they are
# hard to grab in the HUD editor. Reset puts them back there too.
edit('crates/horizon-pvp-hud/src/pvp_hud.rs', lambda s: rep(rep(s, '''#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Layout(pub [Place; 13]);''', '''#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Layout(pub [Place; 13]);
impl Default for Layout {
    // Vesper (phones): in the middle, in two columns down the screen.
    fn default() -> Self {
        Self(std::array::from_fn(|i| Place {
            at: Some((if i % 2 == 0 { 0.42 } else { 0.58 }, 0.22 + (i / 2) as f32 * 0.09)),
            scale: 100,
        }))
    }
}'''), '''            if p == Place::default() {
                continue;
            }''', '''            if p == Layout::default().get(id) {
                continue;
            }'''))


# Android takes the window's surface away while the game is in the background and gives it a new one
# when it comes back (winit's Resumed again, with the same Window). Horizon only makes its window on
# the first Resumed: attach the renderer to the new surface on the later ones, or the game draws on
# the old one and stays black.
def resurface(s, guard, renderer):
    if 'Vesper: Android gives' in s:
        return s
    return rep(s, guard, guard.replace('            return;\n', """            // Vesper: Android gives the window a new surface each time the game comes back.
            #[cfg(target_os = "android")]
            if let Some(renderer) = &mut %s
                && let Err(e) = renderer.recreate_surface()
            {
                log::warn!("Vesper: the window's new surface did not attach ({e})");
            }
            return;
""" % renderer, 1))


edit('crates/horizon-client/src/game/runtime/window_handler.rs', lambda s: resurface(s, """    fn resumed(&mut self, event_loop: &ActiveEventLoop) {
        if self.window.is_some() {
            return;
        }
""", 'self.renderer'))
edit('crates/horizon-client/src/game/runtime/loading_screen.rs', lambda s: resurface(s, """    pub(super) fn resumed(&mut self, event_loop: &ActiveEventLoop) {
        if self.window.is_some() {
            return;
        }
""", 'self.renderer'))

edit('crates/horizon-client/src/game/runtime/client_tick_steps.rs', lambda s: rep(s, '''            self.tick_win_screen()?;
''', '''            // Vesper: what the crosshair is on, for the touch controls.
            #[cfg(target_os = "android")]
            vesper_android_glue::set_target(match self.crosshair_target() {
                Some(mod_api::CrosshairTarget::Entity { .. }) => vesper_android_glue::ENTITY,
                Some(_) => vesper_android_glue::BLOCK,
                None => vesper_android_glue::NOTHING,
            });
            // Vesper: whether holding the screen uses the item in hand (food while it can be eaten, drinks, bows,
            // shields) or breaks.
            #[cfg(target_os = "android")]
            vesper_android_glue::set_hold_uses(self.held().cloned().is_some_and(|stack| {
                let info = self.items().get(&stack.item);
                let food = horizon_client::item_sync::food(&stack, info.and_then(|i| i.food)).is_some();
                let always = horizon_client::item_sync::can_always_eat(&stack, info.is_some_and(|i| i.can_always_eat));
                self.use_duration(&stack) > 0 && (!food || self.can_eat(Some(&stack), always))
            }));
            self.tick_win_screen()?;
'''))
edit('crates/horizon-client/Cargo.toml', lambda s: s if 'vesper-android-glue' in s else rep(
    s, "[target.'cfg(target_os = \"android\")'.dependencies]\n",
    "[target.'cfg(target_os = \"android\")'.dependencies]\n"
    "vesper-android-glue = { path = \"../vesper-android-glue\" }\n"))


# Controllers: Horizon's own controller support (bindings, the menu cursor, the radial menu, glyphs) is in
# the Android build, but its reader (gilrs, the `controllers` feature, off in vesper-horizon-android's
# Cargo.toml) isn't: gilrs has no Android backend. The app reads the pad from Android's key and motion
# events (Gamepad.java) and hands its state over through vesper-android-glue; here the build without a
# reader reads that as its hardware pad, so a controller plays as on desktop. The same as iOS.
edit('crates/horizon-client/src/game/interface/pad/mod.rs', lambda s: rep(s, '''    impl Pads {
        pub(super) fn read(&mut self) -> PadState {
            PadState::default()
        }
''', '''    impl Pads {
        pub(super) fn read(&mut self) -> PadState {
            // Vesper: the phone's controller (Gamepad.java, through vesper-android-glue).
            #[cfg(target_os = "android")]
            return self.vesper_pad();
            #[cfg(not(target_os = "android"))]
            PadState::default()
        }
        #[cfg(target_os = "android")]
        fn vesper_pad(&mut self) -> PadState {
            use horizon_client::gamepad::GlyphStyle;
            for change in vesper_android_glue::take_pad_changes() {
                let change = match change {
                    vesper_android_glue::PadChange::Connected(family) => {
                        let style = match family {
                            1 => GlyphStyle::Xbox,
                            2 => GlyphStyle::PlayStation,
                            3 => GlyphStyle::Nintendo,
                            _ => GlyphStyle::Auto,
                        };
                        self.style = style;
                        super::Connection::Connected(style)
                    }
                    vesper_android_glue::PadChange::Disconnected => super::Connection::Disconnected { active: true },
                };
                self.connections.push(change);
            }
            let pad = vesper_android_glue::pad();
            PadState { buttons: pad.buttons, left: pad.left, right: pad.right, triggers: pad.triggers }
        }
'''))


# Wasm mods link at load against the game's standard library member, horizon-wasm-std.wasm, which Horizon
# looks for beside its program. An app's program is Android's app_process, so Vesper ships the member in the
# APK (build.sh) and names it in VESPER_WASM_STD. Without it every wasm mod says "this game has no wasm
# standard library member".
WASM_STD_OLD = """            let std = std::env::current_exe()
                .ok()
                .and_then(|exe| std::fs::read(exe.with_file_name("horizon-wasm-std.wasm")).ok());"""
WASM_STD_NEW = """            let std = std::env::var_os("VESPER_WASM_STD")
                .and_then(|path| std::fs::read(path).ok())
                .or_else(|| {
                    std::env::current_exe()
                        .ok()
                        .and_then(|exe| std::fs::read(exe.with_file_name("horizon-wasm-std.wasm")).ok())
                });"""
edit('crates/horizon-mod-wasm/src/lib.rs', lambda s: rep(s, WASM_STD_OLD, WASM_STD_NEW))


# Wasm mods compile in the game's own process: Horizon compiles each module in a child copy of its program
# (to stop one that takes too long), and an app's program is Android's app_process, which knows nothing of
# --compile-wasm-module, so every mod would fail with "cannot enforce the 55 second compilation budget".
# Windows Horizon, and Vesper on iOS, compile in their own process the same way.
edit('crates/horizon-mod-wasm/src/module_cache.rs', lambda s: rep(s, """        let child = if cfg!(test) {
            None""", """        // Vesper: an Android app's program is app_process, which can't compile wasm.
        let child = if cfg!(test) || cfg!(target_os = "android") {
            None"""))


# ---------- 3. winit, with the on-screen controls' input ----------
def vendor_winit(src):
    dst = 'third_party/winit'
    if os.path.exists(dst):
        shutil.rmtree(dst)
    shutil.copytree(src, dst)
    android = dst + '/src/platform_impl/android'

    def event_loop(s):
        # Horizon makes its event loops with EventLoop::new(), which on Android needs the app that
        # android_main was given: vesper::set_app keeps it for them.
        s = rep(s, '''        let android_app = attributes.android_app.as_ref().expect(''',
                '''        // Vesper: the app android_main was given, when the caller names none.
        let vesper_app = attributes.android_app.clone().or_else(vesper::app);
        let android_app = vesper_app.as_ref().expect(''')
        # The controls' input, handed to the game with the loop's own events.
        s = rep(s, '''        // Empty the user event buffer
        {
            while let Ok(event) = self.user_events_receiver.try_recv() {
                callback(crate::event::Event::UserEvent(event), self.window_target());
            }
        }
''', '''        // Empty the user event buffer
        {
            while let Ok(event) = self.user_events_receiver.try_recv() {
                callback(crate::event::Event::UserEvent(event), self.window_target());
            }
        }

        // Vesper: what the on-screen controls sent.
        for out in vesper::take() {
            let event = match out {
                vesper::Out::Window(e) => {
                    event::Event::WindowEvent { window_id: window::WindowId(WindowId), event: e }
                },
                vesper::Out::Device(e) => event::Event::DeviceEvent {
                    device_id: event::DeviceId(DeviceId::dummy()),
                    event: e,
                },
            };
            callback(event, self.window_target());
        }
''')
        # A game controller's events go on to the app (Gamepad.java, through GameActivity): flagged unhandled,
        # NativeActivity passes them to the activity's views. Otherwise winit makes touches of the sticks and
        # keyboard keys of the buttons, and B, left to Android, would be Back. Sources and keys as Gamepad.isPadKey.
        s = rep(s, '''        let mut input_status = InputStatus::Handled;
        match event {
            InputEvent::MotionEvent(motion_event) => {''', '''        let mut input_status = InputStatus::Handled;
        // Vesper: a controller's sticks and buttons are the app's (Gamepad.java), not touches or keys.
        {
            const GAMEPAD: u32 = 0x0000_0401;
            const JOYSTICK: u32 = 0x0100_0010;
            let has = |sources: u32, source: u32| sources & source == source;
            let pad = match event {
                InputEvent::MotionEvent(e) => has(u32::from(e.source()), JOYSTICK),
                InputEvent::KeyEvent(e) => {
                    let sources = u32::from(e.source());
                    let key = u32::from(e.key_code());
                    // DPAD_UP..DPAD_CENTER 19-23, BUTTON_A..BUTTON_MODE 96-110, BUTTON_1..16 188-203; Back
                    // stays Escape (a device that isn't a pad could send it, and Android's Back ends the game).
                    (has(sources, GAMEPAD) || has(sources, JOYSTICK))
                        && matches!(key, 19..=23 | 96..=110 | 188..=203)
                },
                _ => false,
            };
            // Vesper: a keyboard's keys too (MouseKeys.java), which also says when Shift and Control are down (winit
            // doesn't on Android). Android's key codes: digits, arrows, letters to Space, Enter to /, Page up and
            // down, Escape to Caps Lock, Home, End, Insert, F1 to F12, the keypad.
            let typed = match event {
                InputEvent::KeyEvent(e) => matches!(
                    u32::from(e.key_code()),
                    7..=16 | 19..=22 | 29..=62 | 66..=76 | 92 | 93 | 111..=115 | 122..=124 | 131..=142 | 144..=160
                ),
                _ => false,
            };
            if pad || typed {
                return InputStatus::Unhandled;
            }
        }
        match event {
            InputEvent::MotionEvent(motion_event) => {''')
        # A wake for the controls' input is a real one, and with input waiting the loop doesn't sleep.
        s = rep(s, '''            if self.running && (self.pending_redraw || self.user_events_receiver.has_incoming()) {''',
                '''            if self.running
                && (self.pending_redraw
                    || self.user_events_receiver.has_incoming()
                    || vesper::pending())
            {''')
        s = rep(s, '''                    if !self.running
                        || (!self.pending_redraw && !self.user_events_receiver.has_incoming())
                    {''', '''                    if !self.running
                        || (!self.pending_redraw
                            && !self.user_events_receiver.has_incoming()
                            && !vesper::pending())
                    {''')
        # The pointer "captures" (Horizon reads mouse look only while it is), and warps are
        # accepted and ignored: the touch controls are the pointer.
        s = rep(s, '''    pub fn set_cursor_position(&self, _: Position) -> Result<(), error::ExternalError> {
        Err(error::ExternalError::NotSupported(error::NotSupportedError::new()))
    }

    pub fn set_cursor_grab(&self, _: CursorGrabMode) -> Result<(), error::ExternalError> {
        Err(error::ExternalError::NotSupported(error::NotSupportedError::new()))
    }''', '''    pub fn set_cursor_position(&self, _: Position) -> Result<(), error::ExternalError> {
        Ok(()) // Vesper: no pointer to move
    }

    pub fn set_cursor_grab(&self, mode: CursorGrabMode) -> Result<(), error::ExternalError> {
        // Vesper: the touch controls are the captured pointer; they read whether it is.
        vesper::set_captured(!matches!(mode, CursorGrabMode::None));
        Ok(())
    }''')
        # Text: the controls show their own text field and keyboard while the game has a text box
        # focused (NativeActivity's soft input reaches few keyboards), so winit only records it.
        s = rep(s, '''    pub fn set_ime_cursor_area(&self, _position: Position, _size: Size) {}

    pub fn set_ime_allowed(&self, allowed: bool) {
        if allowed {
            self.app.show_soft_input(true);
        } else {
            self.app.hide_soft_input(true);
        }
    }''', '''    pub fn set_ime_cursor_area(&self, position: Position, size: Size) {
        // Vesper: where the focused text box is, for the on-screen controls.
        let scale = self.scale_factor();
        let p = position.to_physical::<f64>(scale);
        let s = size.to_physical::<f64>(scale);
        vesper::set_ime_area(p.x, p.y, s.width, s.height);
    }

    pub fn set_ime_allowed(&self, allowed: bool) {
        // Vesper: the on-screen controls bring up their own keyboard.
        vesper::set_ime_allowed(allowed);
    }''')
        # The controls' window takes the focus while the keyboard is up: not a focus loss for the game
        # (Minecraft would ignore the typing and pause).
        s = rep(s, '''                MainEvent::LostFocus => {
                    HAS_FOCUS.store(false, Ordering::Relaxed);''',
                '''                // Vesper: the controls' window has the focus for the keyboard; the game keeps it.
                MainEvent::LostFocus if vesper::overlay_focused() => {},
                MainEvent::LostFocus => {
                    HAS_FOCUS.store(false, Ordering::Relaxed);''')
        if 'pub mod vesper;' not in s:
            s = rep(s, 'mod keycodes;\n', 'mod keycodes;\n// Vesper: the on-screen controls\' input (vesper.rs).\npub mod vesper;\n')
        if 'physicalkey_to_scancode' not in s:
            s += '''
// Vesper: Android reports no scan codes that Horizon could use.
pub(crate) fn physicalkey_to_scancode(_key: crate::keyboard::PhysicalKey) -> Option<u32> {
    None
}

pub(crate) fn scancode_to_physicalkey(_scancode: u32) -> crate::keyboard::PhysicalKey {
    crate::keyboard::PhysicalKey::Unidentified(crate::keyboard::NativeKeyCode::Unidentified)
}
'''
        return s

    edit(android + '/mod.rs', event_loop)

    # The phone's Back button (or gesture) works as Escape: it closes the inventory and menus, and pauses.
    def keycodes(s):
        s = rep(s, '        Keycode::Escape => KeyCode::Escape,\n',
                '        // Vesper: Back is Escape.\n        Keycode::Escape | Keycode::Back => KeyCode::Escape,\n')
        return rep(s, '            Back => Key::Named(NamedKey::BrowserBack),\n',
                   '            // Vesper: Back is Escape.\n            Back => Key::Named(NamedKey::Escape),\n')

    edit(android + '/keycodes.rs', keycodes)
    shutil.copyfile(os.path.join(HERE, 'winit-vesper.rs'), android + '/vesper.rs')
    edit(dst + '/src/platform/android.rs', lambda s: s if 'platform_impl::vesper' in s else
         s + '\n/// Vesper: input from the app\'s on-screen controls.\n#[cfg(android_platform)]\npub use crate::platform_impl::vesper;\n')

    # Horizon uses the unmodified key and scan codes, which winit has only on desktops.
    # Android: the unmodified key is the logical key, and there are no scan codes.
    def platform_mod(s):
        s = rep(s, '    orbital_platform,\n    docsrs\n))]\npub mod modifier_supplement;',
                '    orbital_platform,\n    android_platform,\n    docsrs\n))]\npub mod modifier_supplement;')
        s = rep(s, '#[cfg(any(windows_platform, macos_platform, x11_platform, wayland_platform, docsrs))]\npub mod scancode;',
                '#[cfg(any(windows_platform, macos_platform, x11_platform, wayland_platform, android_platform, docsrs))]\npub mod scancode;')
        return s

    edit(dst + '/src/platform/mod.rs', platform_mod)

    def modifier_supplement(s):
        s = rep(s, '''    fn text_with_all_modifiers(&self) -> Option<&str> {
        self.platform_specific.text_with_all_modifiers.as_ref().map(|s| s.as_str())
    }''', '''    fn text_with_all_modifiers(&self) -> Option<&str> {
        #[cfg(target_os = "android")]
        return self.text.as_ref().map(|s| s.as_str());
        #[cfg(not(target_os = "android"))]
        self.platform_specific.text_with_all_modifiers.as_ref().map(|s| s.as_str())
    }''')
        s = rep(s, '''    fn key_without_modifiers(&self) -> Key {
        self.platform_specific.key_without_modifiers.clone()
    }''', '''    fn key_without_modifiers(&self) -> Key {
        #[cfg(target_os = "android")]
        return self.logical_key.clone();
        #[cfg(not(target_os = "android"))]
        self.platform_specific.key_without_modifiers.clone()
    }''')
        return s

    edit(dst + '/src/platform/modifier_supplement.rs', modifier_supplement)


vendor_winit(sys.argv[1])


def workspace(s):
    if 'third_party/winit' not in s:
        s = rep(s, '[patch.crates-io]\n',
                '[patch.crates-io]\n# Vesper: winit with the on-screen controls\' input (Android).\n'
                'winit = { path = "third_party/winit" }\n')
        s = rep(s, '[workspace]\nexclude = [', '[workspace]\nexclude = ["third_party/winit", ')
    if 'crates/vesper-horizon-android' not in s:
        s = rep(s, 'members = [\n', 'members = [\n    "crates/vesper-horizon-android",\n    "crates/vesper-android-glue",\n    "crates/vesper-voice",\n    "crates/vesper-voice/engine",\n')
    return s


edit('Cargo.toml', workspace)

# ---------- 4. Vesper's crates ----------
for name in ('vesper-horizon-android', 'vesper-android-glue', 'vesper-voice'):
    dst = 'crates/' + name
    if os.path.exists(dst):
        shutil.rmtree(dst)
    # Voice chat is the iPhone's too, kept there.
    shutil.copytree(os.path.join(HERE, '..', '..', 'ios', 'horizon', name) if name == 'vesper-voice' else os.path.join(HERE, name), dst)
    if name == 'vesper-android-glue':
        # The hotbar's place, the same file as the iPhone's.
        shutil.copyfile(os.path.join(HERE, '..', '..', 'ios', 'horizon', 'vesper-target', 'place.rs'), dst + '/place.rs')
    print('copied:', dst)
