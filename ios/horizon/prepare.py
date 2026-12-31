"""Readies a Horizon checkout for Vesper's iOS build. Run it from the checkout:

    python3 prepare.py WINIT_SRC

WINIT_SRC is winit 0.30.13 from cargo's registry (after `cargo fetch`). The script
1. keeps Horizon's desktop-only code off iOS,
2. lets the main thread pass the guest stack check (Vesper gives it the stack itself),
3. copies winit into third_party/winit with two iOS changes and patches the workspace to it,
4. adds Vesper's static library crate (vesper-horizon) to the workspace.
Each step is skipped when the checkout already has it, so it works across Horizon versions.
"""
import os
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


# ---------- 1. Horizon's desktop-only code ----------

# horizon-hdr: Vulkan HDR calls exist on no Apple platform (wgpu has no Vulkan backend there).
# The functions stay on iOS as stubs, so callers gated only on "not macOS" still build.
def hdr_lib(s):
    if 'iOS: no Vulkan' in s:
        return s
    s = s.replace('#[cfg(not(target_os = "macos"))]', '#[cfg(not(target_vendor = "apple"))]')
    s = s.replace('#[cfg(all(test, not(target_os = "macos")))]', '#[cfg(all(test, not(target_vendor = "apple")))]')
    s = rep(s, '    #[cfg(target_os = "macos")]\n    let _ = (device, surface, peak, black);',
            '    #[cfg(target_vendor = "apple")]\n    let _ = (device, surface, peak, black);')
    s += '''
/// iOS: no Vulkan, so wgpu opens the device itself.
#[cfg(all(target_vendor = "apple", not(target_os = "macos")))]
pub fn open_vulkan_device(
    _adapter: &wgpu::Adapter,
    _desc: &wgpu::DeviceDescriptor<'_>,
) -> Option<Result<(wgpu::Device, wgpu::Queue), wgpu::RequestDeviceError>> {
    None
}

/// iOS: not a Vulkan adapter.
#[cfg(all(target_vendor = "apple", not(target_os = "macos")))]
pub fn vulkan_multi_draw_limit(_adapter: &wgpu::Adapter) -> Option<u32> {
    None
}
'''
    return s


edit('crates/horizon-hdr/src/lib.rs', hdr_lib)
# The Vulkan device calls for VR and upscaler mods: iOS takes the stubs macOS has.
edit('crates/horizon-hdr/src/vulkan_interop.rs', lambda s: s.replace('target_os = "macos"', 'target_vendor = "apple"'))
edit('crates/horizon-hdr/Cargo.toml', lambda s: rep(
    s, "[target.'cfg(not(target_os = \"macos\"))'.dependencies]",
    "[target.'cfg(not(target_vendor = \"apple\"))'.dependencies]"))

# What the crosshair is on, each client tick, for Vesper's touch controls: a tap attacks a mob
# and uses or places on a block, as on phone Minecraft. vesper_horizon_set_target is in
# crates/vesper-target, which vesper-horizon reads (horizon-client forbids unsafe code).
edit('crates/horizon-client/src/game/runtime/client_tick_steps.rs', lambda s: rep(s, '''            self.tick_win_screen()?;
            self.native_configs_tick_client();
''', '''            // Vesper: what the crosshair is on, for the touch controls.
            #[cfg(target_os = "ios")]
            vesper_target::set(match self.crosshair_target() {
                Some(mod_api::CrosshairTarget::Entity { .. }) => vesper_target::ENTITY,
                Some(_) => vesper_target::BLOCK,
                None => vesper_target::NOTHING,
            });
            // Vesper: whether holding the screen uses the item in hand (food while it can be eaten, drinks, bows,
            // shields) or breaks.
            #[cfg(target_os = "ios")]
            vesper_target::set_hold_uses(self.held().cloned().is_some_and(|stack| {
                let info = self.items().get(&stack.item);
                let food = horizon_client::item_sync::food(&stack, info.and_then(|i| i.food)).is_some();
                let always = horizon_client::item_sync::can_always_eat(&stack, info.is_some_and(|i| i.can_always_eat));
                self.use_duration(&stack) > 0 && (!food || self.can_eat(Some(&stack), always))
            }));
            // Vesper: the hotbar, for the hotbar slot buttons.
            #[cfg(target_os = "ios")]
            vesper_target::set_hotbar(
                self.selected as u8,
                (0..9).filter(|&i| self.inventory.get(i).is_some_and(Option::is_some)).fold(0, |m, i| m | 1 << i),
            );
            self.tick_win_screen()?;
            self.native_configs_tick_client();
'''))

# Vesper's hotbar slot buttons (VesperHorizonControls.m): the game draws each slot's item in its
# button, larger, with its count and durability, as in the hotbar.
edit('crates/horizon-client/src/game/interface/hud.rs', lambda s: rep(s, '''                    g.hotbar_items = items;
''', '''                    g.hotbar_items = items;
                    // Vesper: the hotbar slot buttons' items.
                    #[cfg(target_os = "ios")]
                    for [slot, cx, cy, bw, bh] in vesper_target::slot_buttons() {
                        let Some(stack) = g.inventory.get(slot as usize).and_then(Option::as_ref) else {
                            continue;
                        };
                        let (cx, cy) = (cx * wi as f32, cy * hi as f32);
                        let side = (bw * wi as f32).min(bh * hi as f32) * 0.62;
                        let start = batch.vertices.len();
                        g.draw_item(batch, stack, cx - 8.0, cy - 8.0);
                        batch.scale_since(start, cx, cy, side / 16.0, side / 16.0);
                    }
'''))
# Controllers: Horizon's own controller support (bindings, the menu cursor, the radial menu) is in the
# iOS build, but its reader (gilrs, the `controllers` feature) isn't: gilrs has no iOS backend. The
# app reads the pad with Apple's GameController (VesperGamepad.m) and hands its state over through
# vesper-target; here the build without a reader reads that as its hardware pad, so a controller
# plays as on desktop.
edit('crates/horizon-client/src/game/interface/pad/mod.rs', lambda s: rep(s, '''    impl Pads {
        pub(super) fn read(&mut self) -> PadState {
            PadState::default()
        }
''', '''    impl Pads {
        pub(super) fn read(&mut self) -> PadState {
            // Vesper: the iPhone's or iPad's controller (VesperGamepad.m, through vesper-target).
            #[cfg(target_os = "ios")]
            return self.vesper_pad();
            #[cfg(not(target_os = "ios"))]
            PadState::default()
        }
        #[cfg(target_os = "ios")]
        fn vesper_pad(&mut self) -> PadState {
            use horizon_client::gamepad::GlyphStyle;
            for change in vesper_target::take_pad_changes() {
                let change = match change {
                    vesper_target::PadChange::Connected(family) => {
                        let style = match family {
                            1 => GlyphStyle::Xbox,
                            2 => GlyphStyle::PlayStation,
                            3 => GlyphStyle::Nintendo,
                            _ => GlyphStyle::Auto,
                        };
                        self.style = style;
                        super::Connection::Connected(style)
                    }
                    vesper_target::PadChange::Disconnected => super::Connection::Disconnected { active: true },
                };
                self.connections.push(change);
            }
            let pad = vesper_target::pad();
            PadState { buttons: pad.buttons, left: pad.left, right: pad.right, triggers: pad.triggers }
        }
'''))

# Open Pack Folder: iOS starts no programs, so the folder opens in the Files app, through vesper-target.
edit('crates/horizon-client/src/desktop.rs', lambda s: rep(s, '''pub fn open_path(path: &Path) -> io::Result<()> {
''', '''pub fn open_path(path: &Path) -> io::Result<()> {
    if cfg!(target_os = "ios") {
        #[cfg(target_os = "ios")]
        vesper_target::open_folder(&std::fs::canonicalize(path)?);
        return Ok(());
    }
'''))
# desktop.rs (Open Pack Folder) is horizon-client-lib's, the rest horizon-client's.
for crate in ('horizon-client', 'horizon-client-lib'):
    edit(f'crates/{crate}/Cargo.toml', lambda s: s if 'vesper-target' in s else
         s + '\n[target.\'cfg(target_os = "ios")\'.dependencies]\nvesper-target = { path = "../vesper-target" }\n')

# horizon-client-input: arboard has no iOS backend (on iOS it picks its Linux one and pulls in Wayland).
edit('crates/horizon-client-input/Cargo.toml', lambda s: rep(
    s, "[target.'cfg(not(target_os = \"android\"))'.dependencies]\narboard",
    "[target.'cfg(not(any(target_os = \"android\", target_os = \"ios\")))'.dependencies]\narboard"))
edit('crates/horizon-client-input/src/clipboard.rs', lambda s: s if 'target_os = "ios"' in s else (
    s.replace('#[cfg(target_os = "android")]', '#[cfg(any(target_os = "android", target_os = "ios"))]')
     .replace('#[cfg(not(target_os = "android"))]', '#[cfg(not(any(target_os = "android", target_os = "ios")))]')))


# Wasm mods: iOS gives an app no memory it may write code into and run (no JIT), so mods run in
# wasmtime's interpreter (Pulley) there, and in a small memory reservation (an iPhone app has a few GB
# of address space, not wasmtime's 4 GiB per memory). The game's wasm standard library member
# (horizon-wasm-std.wasm, beside the executable) is built by build.sh.
edit('crates/horizon-mod-wasm/src/runtime.rs', lambda s: rep(s, """    config.epoch_interruption(ENGINE_CONFIG.1);
    config.max_wasm_stack(horizon_guest_stack::GUEST_STACK_BYTES);
""", """    config.epoch_interruption(ENGINE_CONFIG.1);
    // Vesper: no JIT on iOS: the interpreter, in a small reservation that grows by moving.
    #[cfg(target_os = "ios")]
    {
        config.target("pulley64").expect("wasmtime has Pulley");
        config.memory_reservation(0);
        config.memory_guard_size(0);
        config.memory_reservation_for_growth(1 << 20);
    }
    config.max_wasm_stack(horizon_guest_stack::GUEST_STACK_BYTES);
"""))

# Wasm mods compile in the game's own process on iOS: Horizon compiles each module in a child copy
# of the game (to stop one that takes too long), and iOS lets no app start another process, so every
# mod failed with "cannot enforce the 55 second compilation budget: Operation not permitted". Windows
# Horizon compiles in its own process the same way.
edit('crates/horizon-mod-wasm/src/module_cache.rs', lambda s: rep(s, """        let child = if cfg!(test) {
            None""", """        // Vesper: iOS starts no child processes.
        let child = if cfg!(test) || cfg!(target_os = "ios") {
            None"""))

# Terrain never goes through mesh shaders on iOS. Horizon times each way of drawing it at the first start and
# picks mesh shaders as the fastest, but on A14 to A16 and M1/M2 Metal starts at most 1024 mesh workgroups a
# draw and the rest are dropped: the ground is missing and only water draws, with nothing in the log
# (horizon-rust/horizon#24141). Horizon 690deaca8 turns them off for those GPUs only; here it's every iPhone
# and iPad, which draw terrain flat, as Horizon does on every Metal GPU without mesh shaders.
edit('crates/horizon-client-render/src/gfx/mesh_shader.rs', lambda s: rep(s, """    if adapter.get_info().device_type == wgpu::DeviceType::Cpu {
        crate::graphics::MeshPipelineOffer::Software
    } else if""", """    if adapter.get_info().device_type == wgpu::DeviceType::Cpu {
        crate::graphics::MeshPipelineOffer::Software
    } else if cfg!(target_os = "ios") {
        // Vesper: they leave the ground undrawn on most iPhones.
        crate::graphics::MeshPipelineOffer::Unsupported
    } else if"""))

sys.path.insert(0, HERE)
import phone_shaders  # noqa: E402
phone_shaders.apply(edit, rep)
import phone_typing  # noqa: E402
phone_typing.apply(edit, rep)
import phone_hotbar  # noqa: E402
phone_hotbar.apply(edit, rep, 'vesper_target', 'ios')
import phone_sticks  # noqa: E402
phone_sticks.apply(edit, rep)
import phone_net  # noqa: E402
phone_net.apply()
import phone_hitboxes  # noqa: E402
phone_hitboxes.apply(edit, rep)

# The game waited for its next screen image with no time limit, so when the images didn't come back
# (seen right after a shader pack was turned off) the picture froze for good. Now the wait ends after a
# second, and after three in a row the screen's surface is made again.
edit('third_party/wgpu-hal/src/metal/surface.rs', lambda s: rep(s,
    """            render_layer.setAllowsNextDrawableTimeout(false);
        }
        if OsFeatures::display_sync() {""",
    """            // Vesper: iOS ends the wait after a second.
            render_layer.setAllowsNextDrawableTimeout(cfg!(target_os = "ios"));
        }
        if OsFeatures::display_sync() {"""))
edit('crates/horizon-client-render/src/gfx.rs', lambda s: rep(rep(rep(rep(s,
    """            Some(wgpu::CurrentSurfaceTexture::Timeout) => {
                return self.refuse(NotDrawn::AcquireTimeout);
""", """            Some(wgpu::CurrentSurfaceTexture::Timeout) => {
                // Vesper
                self.acquire_timeouts += 1;
                log::warn!("Vesper: no screen image after a second ({})", self.acquire_timeouts);
                if self.acquire_timeouts % 3 == 0 {
                    self.recreate_surface()?;
                }
                return self.refuse(NotDrawn::AcquireTimeout);
"""), """            self.acquire_validation_failures = 0;
            self.frame_gen.paused = false;
""", """            self.acquire_validation_failures = 0;
            self.acquire_timeouts = 0;
            self.frame_gen.paused = false;
"""), """    acquire_validation_failures: u32,
""", """    acquire_validation_failures: u32,
    acquire_timeouts: u32,
"""), """            acquire_validation_failures: 0,
""", """            acquire_validation_failures: 0,
            acquire_timeouts: 0,
"""))
# Metal says why a frame's commands failed only here, and nothing wrote it down.
edit('third_party/wgpu-hal/src/metal/mod.rs', lambda s: rep(rep(s,
    """                let block = block2::RcBlock::new(move |_cmd_buf| {
""", """                let block = block2::RcBlock::new(move |cmd_buf: core::ptr::NonNull<ProtocolObject<dyn MTLCommandBuffer>>| {
                    // Vesper: SAFETY: Metal passes the buffer that finished.
                    let done = unsafe { cmd_buf.as_ref() };
                    if done.status() == MTLCommandBufferStatus::Error {
                        log::error!("Vesper: the GPU gave up a frame: {:?}", done.error());
                    }
"""), "MTLBuffer, MTLCommandBuffer, MTLCommandQueue,", "MTLBuffer, MTLCommandBuffer, MTLCommandBufferStatus, MTLCommandQueue,"))

# horizon-dualsense: the Xbox/DualShock HID helpers use hidapi, which iOS lacks
# (newer Horizon already keeps them off iOS).
def xbox(s):
    # Horizon 0.2.110 keeps most of the file off iOS but not these three.
    if '#[cfg(not(windows))]\nfn write_bluetooth(' not in s:
        return s
    s = rep(s, '#[cfg(not(windows))]\nfn write_bluetooth(', '#[cfg(not(any(windows, target_os = "ios")))]\nfn write_bluetooth(')
    s = rep(s, '\nfn log_open(', '\n#[cfg(not(target_os = "ios"))]\nfn log_open(')
    s = rep(s, '\nfn is_sonys_dualshock(', '\n#[cfg(not(target_os = "ios"))]\nfn is_sonys_dualshock(')
    return s


if os.path.exists('crates/horizon-dualsense/src/xbox/device.rs'):
    edit('crates/horizon-dualsense/src/xbox/device.rs', xbox)


# The PvP & HUD widgets start in the middle of the screen, a little apart, instead of in the
# corners: on a phone the top corners sit under the notch and the top buttons, where they are
# hard to grab in the HUD editor. Reset puts them back there too.
edit('crates/horizon-pvp-hud/src/pvp_hud.rs', lambda s: rep(rep(s, '''#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Layout(pub [Place; 13]);''', '''#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Layout(pub [Place; 13]);
impl Default for Layout {
    // Vesper (iOS): in the middle, in two columns down the screen.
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


# Quit Game on the title screen goes back to Vesper's page and keeps the game there, ready to
# play again (winit-vesper.rs); an iOS app can't end itself, and the game can't start twice.
# The game's title screen (after loading), with its music stopped; then the startup menu's.
edit('crates/horizon-client/src/game/world/world_session.rs', lambda s: rep(s,
    '            Action::Quit => {\n'
    '                self.begin_closing_save(true)?;\n'
    '                event_loop.set_control_flow(ControlFlow::Poll);\n'
    '            }\n',
    '            #[cfg(target_os = "ios")]\n'
    '            Action::Quit => {\n'
    '                self.audio.stop_all();\n'
    '                winit::platform::ios::vesper::quit_to_vesper();\n'
    '            }\n'
    '            #[cfg(not(target_os = "ios"))]\n'
    '            Action::Quit => {\n'
    '                self.begin_closing_save(true)?;\n'
    '                event_loop.set_control_flow(ControlFlow::Poll);\n'
    '            }\n'))
edit('crates/horizon-client/src/game/interface/startup_menu.rs', lambda s: rep(s,
    '            Action::Quit => event_loop.exit(),\n',
    '            #[cfg(target_os = "ios")]\n'
    '            Action::Quit => winit::platform::ios::vesper::quit_to_vesper(),\n'
    '            #[cfg(not(target_os = "ios"))]\n'
    '            Action::Quit => event_loop.exit(),\n'))


# ---------- 2. The guest stack on iOS's main thread ----------
# iOS gives the main thread 1 MiB, and an app can't link a bigger one. Vesper's library
# (vesper-horizon) moves the main thread onto a mapped stack of the full size before the
# game starts, which libpthread doesn't know about: so the main thread isn't measured.
def guest_stack(s):
    if 'Vesper: the main thread' in s:
        return s
    return rep(
        s,
        '    #[cfg(target_vendor = "apple")]\n    {\n        // SAFETY: pthread_self names the live calling thread.\n',
        '    // Vesper: the main thread runs on the stack vesper-horizon mapped for it.\n'
        '    #[cfg(target_os = "ios")]\n'
        '    // SAFETY: pthread_main_np only reads the calling thread\'s identity.\n'
        '    if unsafe { libc::pthread_main_np() } != 0 {\n'
        '        return Ok(());\n'
        '    }\n'
        '    #[cfg(target_vendor = "apple")]\n    {\n        // SAFETY: pthread_self names the live calling thread.\n')


edit('crates/horizon-guest-stack/src/lib.rs', guest_stack)


# horizon-mod-package: the launcher's holder exists only on desktops; with none, a game started
# by itself leases nothing (older Horizon called the holder here on every OS).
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


# horizon-client and horizon-game: older Horizon enters and acquires the holder on every OS;
# newer Horizon does it only on the desktops, as here.
DESKTOP = '#[cfg(any(target_os = "linux", target_os = "macos", windows))]'


def entry(s):
    s = rep(s, '    horizon_mod_package::holder::enter();\n',
            '    ' + DESKTOP + '\n    horizon_mod_package::holder::enter();\n')
    s = rep(s, '    let capture = horizon_mod_package::holder::acquire(&launch);\n',
            '    ' + DESKTOP + '\n    let capture = horizon_mod_package::holder::acquire(&launch);\n'
            '    #[cfg(not(any(target_os = "linux", target_os = "macos", windows)))]\n    let capture = None;\n')
    return s


def game_lib(s):
    return rep(s, '    let startup = horizon_client::entry::prepare();\n    std::hint::black_box(&horizon_mod_package::holder::CAPABILITY);\n',
               '    let startup = horizon_client::entry::prepare();\n    ' + DESKTOP + '\n    std::hint::black_box(&horizon_mod_package::holder::CAPABILITY);\n')


edit('crates/horizon-client/src/entry.rs', entry)
edit('crates/horizon-game/src/lib.rs', game_lib)


# ---------- 3. winit, attached to Vesper's running app ----------
def vendor_winit(src):
    dst = 'third_party/winit'
    if os.path.exists(dst):
        shutil.rmtree(dst)
    shutil.copytree(src, dst)
    ios = dst + '/src/platform_impl/ios'

    # run_app: winit starts UIKit itself (UIApplicationMain). Vesper already runs UIKit, so the
    # loop attaches to it: launch is over, the app is active, and the main run loop runs on
    # here (run_app never returns on iOS, attached or not).
    def event_loop(s):
        s = rep(s, '''        assert!(
            application.is_none(),
            "\\
                `EventLoop` cannot be `run` after a call to `UIApplicationMain` on iOS\\nNote: \\
             `EventLoop::run_app` calls `UIApplicationMain` on iOS",
        );
''', '''        // Vesper: an app that already runs UIKit hosts the loop.
        let attached = application.is_some();
''')
        s = rep(s, '''        app_state::will_launch(self.mtm, handler);
''', '''        app_state::will_launch(self.mtm, handler);

        if attached {
            app_state::did_finish_launching(self.mtm);
            app_state::handle_nonuser_event(self.mtm, EventWrapper::StaticEvent(Event::Resumed));
            loop {
                unsafe { core_foundation::runloop::CFRunLoopRun() };
                // Vesper: the game ended (an error; Quit Game only pauses it, vesper.rs) and stopped
                // the loop. It shuts down as when iOS ends an app (its windows destroyed, then
                // LoopExiting), then Vesper's page comes back; run never returns.
                if super::vesper::exit_requested() && !super::vesper::quit_done() {
                    if let Some(app) = &application {
                        app_state::terminated(app);
                    }
                    extern "C" {
                        fn vesper_horizon_quit();
                    }
                    unsafe { vesper_horizon_quit() };
                    super::vesper::pause_for_good();
                }
                // Quit Game, or the game ended: Vesper's page runs here, on the main stack.
                super::vesper::run_paused();
            }
        }
''')
        # Quit Game asks the loop to exit, which winit ignores on iOS: Vesper ends the app instead.
        s = rep(s, '''    pub(crate) fn exit(&self) {
        // https://developer.apple.com/library/archive/qa/qa1561/_index.html
        // it is not possible to quit an iOS app gracefully and programmatically
        tracing::warn!("`ControlFlow::Exit` ignored on iOS");
    }

    pub(crate) fn exiting(&self) -> bool {
        false
    }''', '''    pub(crate) fn exit(&self) {
        // Vesper: Quit Game closes the app (vesper.rs stops the loop; `run` ends it).
        super::vesper::request_exit();
    }

    pub(crate) fn exiting(&self) -> bool {
        super::vesper::exit_requested()
    }''')
        return s

    edit(ios + '/event_loop.rs', event_loop)

    # While Vesper's page shows (Quit Game), the run loop observers leave the game alone. And the
    # game shuts down once: iOS ending the app (Close Vesper) after it ended finds it done.
    def app_state(s):
        s = rep(s, '''pub(crate) fn terminated(application: &UIApplication) {
    let mtm = MainThreadMarker::from(application);
''', '''pub(crate) fn terminated(application: &UIApplication) {
    let mtm = MainThreadMarker::from(application);
    if AppState::get_mut(mtm).has_terminated() {
        return;
    }
''')
        for f in ('handle_wakeup_transition', 'handle_main_events_cleared', 'handle_events_cleared'):
            s = rep(s, 'pub fn %s(mtm: MainThreadMarker) {\n' % f,
                    'pub fn %s(mtm: MainThreadMarker) {\n    if super::vesper::paused() {\n        return;\n    }\n' % f)
        return s

    edit(ios + '/app_state.rs', app_state)

    # Windows: in an app with scenes (Vesper's), a window shows only in a scene.
    def window(s):
        return rep(s, '''        let this: Retained<Self> = unsafe { msg_send_id![mtm.alloc(), initWithFrame: frame] };
''', '''        let this: Retained<Self> = unsafe { msg_send_id![mtm.alloc(), initWithFrame: frame] };

        // Vesper: put the window in the app's scene.
        unsafe {
            let app: Option<Retained<UIApplication>> =
                msg_send_id![UIApplication::class(), sharedApplication];
            if let Some(app) = app {
                let scenes: Retained<AnyObject> = msg_send_id![&app, connectedScenes];
                let scene: Option<Retained<AnyObject>> = msg_send_id![&scenes, anyObject];
                if let Some(scene) = scene {
                    let is_window_scene: bool =
                        msg_send![&scene, isKindOfClass: class!(UIWindowScene)];
                    if is_window_scene {
                        let _: () = msg_send![&this, setWindowScene: &*scene];
                    }
                }
            }
        }
''')

    edit(ios + '/window.rs', window)

    # The on-screen controls (winit-vesper.rs) drive the newest window; the pointer "captures"
    # (Horizon reads mouse look only while it is), and warps are accepted and ignored.
    def window_input(s):
        s = rep(s, '''        let window = WinitUIWindow::new(mtm, &window_attributes, frame, &view_controller);
''', '''        let window = WinitUIWindow::new(mtm, &window_attributes, frame, &view_controller);
        super::vesper::set_window(window.id());
''')
        s = rep(s, '''    pub fn set_cursor_position(&self, _position: Position) -> Result<(), ExternalError> {
        Err(ExternalError::NotSupported(NotSupportedError::new()))
    }''', '''    pub fn set_cursor_position(&self, _position: Position) -> Result<(), ExternalError> {
        Ok(()) // Vesper: no pointer to move
    }''')
        s = rep(s, '''    pub fn set_cursor_grab(&self, _: CursorGrabMode) -> Result<(), ExternalError> {
        Err(ExternalError::NotSupported(NotSupportedError::new()))
    }''', '''    pub fn set_cursor_grab(&self, mode: CursorGrabMode) -> Result<(), ExternalError> {
        // Vesper: the touch controls are the captured pointer; they read whether it is.
        super::vesper::set_captured(!matches!(mode, CursorGrabMode::None));
        Ok(())
    }''')
        return s

    edit(ios + '/window.rs', window_input)

    # The game fills the screen: a phone has no desktop-sized window, so the size Horizon asks
    # for is ignored (it left Vesper's own screen showing beside the game).
    edit(ios + '/window.rs', lambda s: rep(s, '''        let frame = match window_attributes.inner_size {
            Some(dim) => {
                let scale_factor = screen.scale();
                let size = dim.to_logical::<f64>(scale_factor as f64);
                CGRect {
                    origin: screen_bounds.origin,
                    size: CGSize { width: size.width as _, height: size.height as _ },
                }
            },
            None => screen_bounds,
        };
''', '''        // Vesper: always the whole screen.
        let frame = screen_bounds;
'''))

    # The game's size is the whole screen. winit gives the safe area (the screen less the status
    # bar, or an iPhone's rounded corners and camera), so the game drew a smaller picture that
    # iOS stretched over the screen.
    edit(ios + '/window.rs', lambda s: rep(s, '''    pub fn inner_size(&self) -> PhysicalSize<u32> {
        let scale_factor = self.scale_factor();
        let safe_area = self.safe_area_screen_space();
        let size = LogicalSize {
            width: safe_area.size.width as f64,
            height: safe_area.size.height as f64,
        };
''', '''    pub fn inner_size(&self) -> PhysicalSize<u32> {
        let scale_factor = self.scale_factor();
        // Vesper: the whole screen, not the safe area (the game fills the screen); the window's
        // own bounds, not turned into the screen's space (see layoutSubviews below).
        let safe_area = self.window.bounds();
        let size = LogicalSize {
            width: safe_area.size.width as f64,
            height: safe_area.size.height as f64,
        };
'''))

    # The size the game draws at, from the window's own bounds: winit turned them into the
    # screen's space, and while iOS turns the app back to landscape after its snapshot for the app
    # switcher (in portrait, in the background) the two spaces can disagree for a moment. Width
    # and height came out swapped, the game kept a portrait-sized picture that iOS stretched over
    # the landscape screen, and with no later change in size nothing put it right.
    edit(ios + '/view.rs', lambda s: rep(s, '''            let screen_frame = self.convertRect_toCoordinateSpace(window_bounds, &screen_space);
            let scale_factor = screen.scale();
            let size = crate::dpi::LogicalSize {
                width: screen_frame.size.width as f64,
                height: screen_frame.size.height as f64,
            }''', '''            let _ = &screen_space;
            let scale_factor = screen.scale();
            // Vesper: the window's own bounds, the size its layer has.
            let size = crate::dpi::LogicalSize {
                width: window_bounds.size.width as f64,
                height: window_bounds.size.height as f64,
            }'''))
    edit(ios + '/view.rs', lambda s: rep(s, '''            let screen_frame = self.convertRect_toCoordinateSpace(bounds, &screen_space);
            let size = crate::dpi::LogicalSize {
                width: screen_frame.size.width as f64,
                height: screen_frame.size.height as f64,
            };''', '''            let _ = &screen_space;
            // Vesper: the view's own bounds (as in layoutSubviews).
            let size = crate::dpi::LogicalSize {
                width: bounds.size.width as f64,
                height: bounds.size.height as f64,
            };'''))

    # The game slides up over the keyboard while a text box has focus (a transform on this view,
    # VesperHorizonControls.m). winit put the view's frame back to the window's bounds on every
    # layout whenever the two differed, and a moved view's frame differs, so the slide was undone
    # as soon as it was made and the chat box stayed under the keyboard. Only a change in size
    # (the portrait start this is for) puts the frame back now.
    edit(ios + '/view.rs', lambda s: rep(s, '''            let view_frame = self.frame();
            if view_frame != window_bounds {
                self.setFrame(window_bounds);
            }''', '''            // Vesper: the size only, so the slide over the keyboard stays.
            let view_size = self.bounds().size;
            if view_size.width != window_bounds.size.width || view_size.height != window_bounds.size.height {
                self.setFrame(window_bounds);
            }'''))

    # No status bar or home indicator over the game; the edges keep their first swipe for the
    # game (a second swipe goes home).
    edit(ios + '/view_controller.rs', lambda s: rep(s, '''        this.set_prefers_status_bar_hidden(
            window_attributes.platform_specific.prefers_status_bar_hidden,
        );
''', '''        // Vesper: a full-screen game.
        let _ = window_attributes.platform_specific.prefers_status_bar_hidden;
        this.set_prefers_status_bar_hidden(true);
''').replace('''        this.set_prefers_home_indicator_auto_hidden(
            window_attributes.platform_specific.prefers_home_indicator_hidden,
        );
''', '''        let _ = window_attributes.platform_specific.prefers_home_indicator_hidden;
        this.set_prefers_home_indicator_auto_hidden(true);
'''))

    # Return on the iOS keyboard is the Enter key (sends chat, confirms a text box); winit sent
    # it as the character "\n", which the game ignored.
    edit(ios + '/view.rs', lambda s: rep(s, '''            text.to_string().chars().flat_map(|c| {
                let text = smol_str::SmolStr::from_iter([c]);
                // Emit both press and release events
                [ElementState::Pressed, ElementState::Released].map(|state| {
                    EventWrapper::StaticEvent(Event::WindowEvent {
                        window_id,
                        event: WindowEvent::KeyboardInput {
                            event: KeyEvent {
                                text: if state == ElementState::Pressed {
                                    Some(text.clone())
                                } else {
                                    None
                                },
                                state,
                                location: KeyLocation::Standard,
                                repeat: false,
                                logical_key: Key::Character(text.clone()),
                                physical_key: PhysicalKey::Unidentified(
                                    NativeKeyCode::Unidentified,
                                ),
''', '''            text.to_string().chars().flat_map(|c| {
                // Vesper: Return is the Enter key.
                let enter = c == '\\n' || c == '\\r';
                let text = smol_str::SmolStr::from_iter([if enter { '\\r' } else { c }]);
                // Emit both press and release events
                [ElementState::Pressed, ElementState::Released].map(|state| {
                    EventWrapper::StaticEvent(Event::WindowEvent {
                        window_id,
                        event: WindowEvent::KeyboardInput {
                            event: KeyEvent {
                                text: if state == ElementState::Pressed {
                                    Some(text.clone())
                                } else {
                                    None
                                },
                                state,
                                location: KeyLocation::Standard,
                                repeat: false,
                                logical_key: if enter {
                                    Key::Named(NamedKey::Enter)
                                } else {
                                    Key::Character(text.clone())
                                },
                                physical_key: if enter {
                                    PhysicalKey::Code(KeyCode::Enter)
                                } else {
                                    PhysicalKey::Unidentified(NativeKeyCode::Unidentified)
                                },
'''))

    # The keyboard: winit shows it while the game has a text box focused, and Vesper hides it on
    # Return and shows it again on a tap in that box (VesperHorizonControls.m), so it records
    # both here. winit ignored where the box is on iOS.
    edit(ios + '/window.rs', lambda s: rep(rep(s, '''    pub fn set_ime_cursor_area(&self, _position: Position, _size: Size) {
        warn!("`Window::set_ime_cursor_area` is ignored on iOS")
    }
''', '''    pub fn set_ime_cursor_area(&self, position: Position, size: Size) {
        // Vesper: where the focused text box is, for the on-screen controls.
        let scale = self.scale_factor();
        let p = position.to_physical::<f64>(scale);
        let s = size.to_physical::<f64>(scale);
        super::vesper::set_ime_area(p.x, p.y, s.width, s.height);
    }
'''), '''    pub fn set_ime_allowed(&self, allowed: bool) {
        if allowed {''', '''    pub fn set_ime_allowed(&self, allowed: bool) {
        super::vesper::set_ime_allowed(allowed); // Vesper
        if allowed {'''))

    # Return also puts the keyboard away: a search box (the creative inventory's, the recipe
    # book's) keeps the focus, and with it the keyboard over the screen.
    edit(ios + '/view.rs', lambda s: rep(rep(s, '''    fn handle_insert_text(&self, text: &NSString) {
''', '''    fn handle_insert_text(&self, text: &NSString) {
        // Vesper: Return puts the keyboard away (after the Enter below).
        let hide = text.to_string().contains(['\\n', '\\r']);
'''), '''        );
    }

    fn handle_delete_backward(&self) {''', '''        );
        if hide {
            unsafe { self.resignFirstResponder() };
        }
    }

    fn handle_delete_backward(&self) {'''))

    # Landscape only, like Minecraft on a phone: winit's default also allows portrait.
    edit(dst + '/src/platform/ios.rs', lambda s: rep(s, '''    #[default]
    LandscapeAndPortrait,

    Landscape,
''', '''    LandscapeAndPortrait,

    // Vesper: the game is landscape only.
    #[default]
    Landscape,
'''))
    shutil.copyfile(os.path.join(HERE, 'winit-vesper.rs'), ios + '/vesper.rs')
    edit(dst + '/src/platform/ios.rs', lambda s: s if 'platform_impl::vesper' in s else
         s + '\n/// Vesper: input from the app\'s on-screen controls.\npub use crate::platform_impl::vesper;\n')

    # Horizon uses the unmodified key and scan codes, which winit has only on desktops.
    # iOS: the unmodified key is the logical key, and there are no scan codes.
    def platform_mod(s):
        s = rep(s, '    orbital_platform,\n    docsrs\n))]\npub mod modifier_supplement;',
                '    orbital_platform,\n    ios_platform,\n    docsrs\n))]\npub mod modifier_supplement;')
        s = rep(s, '#[cfg(any(windows_platform, macos_platform, x11_platform, wayland_platform, docsrs))]\npub mod scancode;',
                '#[cfg(any(windows_platform, macos_platform, x11_platform, wayland_platform, ios_platform, docsrs))]\npub mod scancode;')
        return s

    edit(dst + '/src/platform/mod.rs', platform_mod)

    def modifier_supplement(s):
        s = rep(s, '''    fn text_with_all_modifiers(&self) -> Option<&str> {
        self.platform_specific.text_with_all_modifiers.as_ref().map(|s| s.as_str())
    }''', '''    fn text_with_all_modifiers(&self) -> Option<&str> {
        #[cfg(target_os = "ios")]
        return self.text.as_ref().map(|s| s.as_str());
        #[cfg(not(target_os = "ios"))]
        self.platform_specific.text_with_all_modifiers.as_ref().map(|s| s.as_str())
    }''')
        s = rep(s, '''    fn key_without_modifiers(&self) -> Key {
        self.platform_specific.key_without_modifiers.clone()
    }''', '''    fn key_without_modifiers(&self) -> Key {
        #[cfg(target_os = "ios")]
        return self.logical_key.clone();
        #[cfg(not(target_os = "ios"))]
        self.platform_specific.key_without_modifiers.clone()
    }''')
        return s

    edit(dst + '/src/platform/modifier_supplement.rs', modifier_supplement)

    def ios_mod(s):
        if 'physicalkey_to_scancode' in s:
            return s
        return s + '''
// Vesper: the on-screen controls' input (vesper.rs).
pub mod vesper;
// Vesper: iOS reports no scan codes.
pub(crate) fn physicalkey_to_scancode(_key: crate::keyboard::PhysicalKey) -> Option<u32> {
    None
}

pub(crate) fn scancode_to_physicalkey(_scancode: u32) -> crate::keyboard::PhysicalKey {
    crate::keyboard::PhysicalKey::Unidentified(crate::keyboard::NativeKeyCode::Unidentified)
}
'''

    edit(ios + '/mod.rs', ios_mod)

    # A crates.io package's Cargo.toml was normalized on publish and is fine as a path crate;
    # its .cargo_vcs_info.json and Cargo.toml.orig are harmless.


vendor_winit(sys.argv[1])


def workspace(s):
    s = rep(s, '[patch.crates-io]\n',
            '[patch.crates-io]\n# Vesper: winit attached to an app that already runs UIKit (iOS).\n'
            'winit = { path = "third_party/winit" }\n')
    s = rep(s, '[workspace]\nexclude = [', '[workspace]\nexclude = ["third_party/winit", ')
    s = rep(s, 'members = [\n', 'members = [\n    "crates/vesper-horizon",\n    "crates/vesper-target",\n    "crates/vesper-voice",\n    "crates/vesper-voice/engine",\n')
    return s


edit('Cargo.toml', workspace)

# ---------- 4. Vesper's static library ----------
dst = 'crates/vesper-horizon'
if os.path.exists(dst):
    shutil.rmtree(dst)
shutil.copytree(os.path.join(HERE, 'vesper-horizon'), dst)
print('copied:', dst)
dst = 'crates/vesper-target'
if os.path.exists(dst):
    shutil.rmtree(dst)
shutil.copytree(os.path.join(HERE, 'vesper-target'), dst)
print('copied:', dst)
dst = 'crates/vesper-voice'
if os.path.exists(dst):
    shutil.rmtree(dst)
shutil.copytree(os.path.join(HERE, 'vesper-voice'), dst)
print('copied:', dst)

# ---------- 5. horizon-prepare on iOS ("Build on this iPhone") ----------
# iOS starts no processes: every Java step runs in the app's own JVM (ios/jdk), through vesper_java.rs in worker.rs's
# place. The preparer's root (research-lock.json, the exporters' sources and classes) is copied for the app by
# build.sh before this runs, so its exporters key is the desktop's.
shutil.copyfile(os.path.join(HERE, 'vesper-prepare', 'vesper_java.rs'), 'crates/horizon-prepare/src/vesper_java.rs')
print('copied: crates/horizon-prepare/src/vesper_java.rs')
if os.path.isdir('crates/vesper-horizon'):
    shutil.copyfile(os.path.join(HERE, 'vesper-prepare', 'entry.rs'), 'crates/vesper-horizon/prepare_entry.rs')
    print('copied: crates/vesper-horizon/prepare_entry.rs')
    shutil.copyfile(os.path.join(HERE, 'vesper-prepare', 'unpack.rs'), 'crates/vesper-horizon/unpack.rs')
    print('copied: crates/vesper-horizon/unpack.rs')
edit('crates/horizon-prepare/src/lib.rs', lambda s: rep(
    s, '\nmod worker;\n',
    '\n#[cfg(not(target_os = "ios"))]\nmod worker;\n'
    '// Vesper: iOS starts no processes; the Java steps run in the app\'s JVM.\n'
    '#[cfg(target_os = "ios")]\n#[path = "vesper_java.rs"]\nmod worker;\n'))


FIND = '''
pub fn find_with_probe(
    major: i64,
    more: &[PathBuf],
    compiler: bool,
    probe: &dyn Fn(Command) -> std::io::Result<Output>,
) -> Result<Jdk, String> {
'''


def prepare_java(s):
    s = rep(s, FIND,
            '\n// Vesper: on iOS the app\'s own JVM (vesper_java.rs) runs every Java step.\n'
            '#[cfg(target_os = "ios")]\n'
            'pub fn find_with_probe(\n    _major: i64,\n    _more: &[PathBuf],\n    _compiler: bool,\n'
            '    _probe: &dyn Fn(Command) -> std::io::Result<Output>,\n) -> Result<Jdk, String> {\n'
            '    Ok(Jdk { javac: PathBuf::from("/vesper/java/bin/javac"), java: PathBuf::from("/vesper/java/bin/java") })\n'
            '}\n\n'
            '#[cfg(not(target_os = "ios"))]' + FIND)
    s = rep(s, '\n    pub fn java(&self, args: &[String], cwd: Option<&Path>, log: &fs::File) -> Result<(), String> {\n',
            '\n    #[cfg(target_os = "ios")]\n'
            '    pub fn java(&self, args: &[String], cwd: Option<&Path>, log: &fs::File) -> Result<(), String> {\n'
            '        crate::worker::run(args, cwd, log)\n'
            '    }\n\n'
            '    #[cfg(not(target_os = "ios"))]\n'
            '    pub fn java(&self, args: &[String], cwd: Option<&Path>, log: &fs::File) -> Result<(), String> {\n')
    return s


edit('crates/horizon-prepare/src/java.rs', prepare_java)


def prepare_lib(s):
    # The app's JVM has one working directory for every program: the data generator's output goes by full path
    # instead of relative to its own.
    old = '"--output".into(),\n                    "out".into(),'
    new = '"--output".into(),\n                    arg(&datagen.join("out")),'
    if old in s:
        s = s.replace(old, new)
    assert new in s, 'not found: the data generator\'s --output'
    return s


edit('crates/horizon-prepare/src/lib.rs', prepare_lib)
