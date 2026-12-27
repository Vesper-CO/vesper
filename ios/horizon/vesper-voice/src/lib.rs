//! Voice chat (README.md): the game's side of [`vesper_voice_engine`]. The hooks here
//! hand the engine the server's voice chat payloads, the keys and where the
//! players are, and draw and keep what it gives back.
use mod_api::{
    self, ClientHost, ClientPacketEvent, ClientStoppingEvent, ClientTickPreEvent, Command, CommandEvent, ConfigPath, Corner, EntityRef, EntityTypeKey, Flow, GuiLayer, GuiLayerDrawEvent, GuiLayerPlacement, Hooks, Identifier,
    InputKeyEvent, KeyConflictContext, KeyRegistration, ModEntry, MouseButtonPostEvent, RegisterClientCommandsEvent,
    RegisterGuiLayersEvent, Registrar, RegistrationContext, RenderGuiPostEvent, ScreenCharTypedPreEvent, ScreenKeyPressedPreEvent,
    ScreenMouseButtonPressedPreEvent, ScreenMouseScrolledPreEvent, ScreenRenderPostEvent, SendPacketError,
    ServerboundPlayPacket, SettingChangedEvent, SettingSpec, Side, Text,
};
use std::sync::{Mutex, MutexGuard, OnceLock, PoisonError};
use vc::ID;
use vesper_voice_engine as vc;

/// For the phone's app: its Talk and Voice buttons and the microphone's permission.
pub use vesper_voice_engine::phone;

/// The mod's manifest: it is compiled into the game, off until the player turns it on.
pub const MANIFEST_TOML: &str = include_str!("../horizon-mod.toml");

pub const BUILT: mod_api::__private::native::BuiltMod =
    mod_api::__private::native::BuiltMod { id: ID, version: env!("CARGO_PKG_VERSION"), side: Side::Client };

pub fn entry() -> ModEntry {
    ModEntry::new(ID, Box::new(Mod::default()))
}

const HUD_LAYER: &str = "voicechat:hud";
const LABELS_LAYER: &str = "voicechat:labels";
/// The protocol version each server answered with, for Automatic.
const SERVERS_FILE: &str = "voicechat/servers.txt";

/// Players are looked for this far around, farther than a server shows them.
const REACH: f64 = 1024.0;
/// Ticks between looks for new players; the known ones are followed each tick.
const LOOK_EVERY: u8 = 5;

/// A setting's name and what it does. In English here: a mod compiled into the game has no language files.
fn words(key: &str) -> (&'static str, &'static str) {
    match key {
        "mode" => ("Speak", "With the Talk button (tap it on and off, or hold Caps Lock), or whenever you are loud enough."),
        "muted" => ("Microphone muted", "Nobody hears you while it is muted; you still hear them."),
        "disabled" => ("Voice chat off", "You hear nobody and nobody hears you."),
        "volume" => ("Voice volume (%)", "How loud everyone's voices are."),
        "mic_gain" => ("Microphone volume (%)", "How much your microphone is made louder or quieter."),
        "threshold" => ("Loud enough (dB)", "How loud you must be to be sent without the Talk button. The menu shows it beside your microphone's level."),
        "protocol" => ("Simple Voice Chat version", "Automatic asks for 2.6.x. Choose 2.7 for a server with that version."),
        "hud" => ("Status on screen", "The connection, your microphone, your group and who is talking."),
        "group_labels" => ("Group names on players", "Each player's voice chat group, above their head."),
        _ => ("", ""),
    }
}

fn settings() -> Vec<SettingSpec> {
    let choice = |key: &str, options: &[&str]| {
        let options: Vec<String> = options.iter().map(|o| (*o).to_owned()).collect();
        SettingSpec::choice(key, words(key).0, options, 0)
    };
    let toggle = |key: &str, on: bool| SettingSpec::toggle(key, words(key).0, on);
    let range = |key: &str, [min, max, step]: [f64; 3], default: f64| {
        SettingSpec::range(key, words(key).0, min, max, step, default)
    };
    let d = vc::Settings::default();
    let all = vec![
        choice("mode", &["With the Talk button", "When you're loud enough"]),
        toggle("muted", d.muted),
        toggle("disabled", d.disabled),
        range("volume", [0.0, 200.0, 5.0], d.volume.into()),
        range("mic_gain", [10.0, 500.0, 5.0], d.mic_gain.into()),
        range("threshold", [-127.0, 0.0, 1.0], d.threshold.into()),
        choice("protocol", &["Automatic", "2.6.x", "2.7"]),
        toggle("hud", d.hud),
        toggle("group_labels", d.group_labels),
    ];
    all.into_iter()
        .map(|spec| {
            let tooltip = words(&spec.key).1;
            spec.tooltip(tooltip)
        })
        .collect()
}

/// `/vc`'s usages, for the chat box to colour and complete.
const USAGES: [&str; 21] = [
    "vc",
    "vc help",
    "vc status",
    "vc mute",
    "vc unmute",
    "vc off",
    "vc on",
    "vc mode ptt",
    "vc mode voice",
    "vc volume <percent:integer>",
    "vc volume <player:word> <percent:integer>",
    "vc gain <percent:integer>",
    "vc threshold <decibels:integer>",
    "vc groups",
    "vc join <group:text>",
    "vc leave",
    "vc create <name:word>",
    "vc create <name:word> normal",
    "vc create <name:word> open",
    "vc create <name:word> isolated",
    "vc create <name:word> <password_and_type:text>",
];

/// The other players the client shows, found every few ticks.
#[derive(Default)]
struct Players {
    known: Vec<(u128, EntityRef)>,
    next_look: u8,
}

#[derive(Default)]
struct Mod {
    /// Whether each key of [`vc::HOTKEYS`] was held when last looked at.
    held: Mutex<[bool; vc::HOTKEYS.len()]>,
    players: Mutex<Players>,
    player_kind: OnceLock<EntityTypeKey>,
    loaded: OnceLock<()>,
    /// The status lines for the next frame.
    placed: Mutex<Vec<Placed>>,
}

/// A status line with its place in the corner.
struct Placed {
    line: vc::Line,
    at: [f32; 2],
    width: f32,
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

fn binding(host: &dyn ClientHost, name: &str) -> String {
    host.mod_key(ID, name).map_or_else(String::new, |(key, modifiers)| vc::binding_label(&key, modifiers.bits))
}

fn menu_shown(host: &dyn ClientHost) -> bool {
    host.mod_screen() == Some(ID)
}

fn say(host: &mut dyn ClientHost, line: &str) {
    // Only text nested deeper than any of these lines is refused.
    let _ = host.chat_line(Text::literal(line));
}

/// Reads what is kept, once.
fn load(host: &dyn ClientHost) {
    vc::load(&|key| host.setting(ID, key));
    let Ok(file) = ConfigPath::new(SERVERS_FILE) else { return };
    if let Ok(text) = host.config_files().read(&file) {
        vc::load_servers(&String::from_utf8_lossy(&text));
    }
}

fn keep(host: &dyn ClientHost, store: Vec<(String, String)>, servers: Option<String>) {
    for (key, value) in store {
        host.set_setting(ID, &key, &value);
    }
    if let (Some(text), Ok(file)) = (servers, ConfigPath::new(SERVERS_FILE)) {
        // Only which version to ask first next time is lost with it.
        let _ = host.config_files().write(&file, text.as_bytes());
    }
}

fn custom_payload(channel: &str, data: &[u8]) -> Option<ServerboundPlayPacket> {
    // A plugin channel's name is far below the 128 bytes one VarInt byte counts.
    let len = u8::try_from(channel.len()).ok().filter(|n| *n < 128)?;
    let mut body = Vec::with_capacity(1 + channel.len() + data.len());
    body.push(len);
    body.extend_from_slice(channel.as_bytes());
    body.extend_from_slice(data);
    Some(ServerboundPlayPacket::new(Identifier::parse("minecraft:custom_payload").ok()?, body))
}

/// Sends in order; from the first the connection can't take yet on, they wait
/// for the next tick.
fn send(host: &mut dyn ClientHost, payloads: Vec<(String, Vec<u8>)>) {
    let mut payloads = payloads.into_iter();
    while let Some((channel, data)) = payloads.next() {
        let Some(packet) = custom_payload(&channel, &data) else { continue };
        if let Err(SendPacketError::NotInPlay | SendPacketError::Backpressure) = host.send_packet(packet) {
            vc::unsent([(channel, data)].into_iter().chain(payloads).collect());
            return;
        }
    }
}

impl Mod {
    /// Each other player's eyes.
    fn players(&self, host: &dyn ClientHost, own: EntityRef, eye: [f64; 3]) -> Vec<(u128, [f64; 3])> {
        let mut players = self.players.lock().unwrap();
        if !vc::in_use() {
            *players = Players::default();
            return Vec::new();
        }
        if players.next_look == 0 {
            players.next_look = LOOK_EVERY;
            let level = host.client_session().client_level();
            let kind = self.player_kind.get();
            players.known = level
                .and_then(|level| level.entities_in(host, eye.map(|v| v - REACH), eye.map(|v| v + REACH)))
                .unwrap_or_default()
                .into_iter()
                .filter(|e| *e != own && e.kind(host).as_ref() == kind)
                .filter_map(|e| Some((e.known_uuid(host)?, e)))
                .collect();
        }
        players.next_look -= 1;
        players.known.iter().filter_map(|(id, e)| Some((*id, e.eye_position(host)?))).collect()
    }

    /// The keys' presses and releases since the last look. A press counts only
    /// while playing; letting go always does. A key held through a screen is
    /// no new press when the screen closes.
    fn keys(&self, host: &mut dyn ClientHost) {
        for (i, (name, ..)) in vc::HOTKEYS.iter().enumerate() {
            let Some((key, _)) = host.mod_key(ID, name) else { continue };
            let active = host.is_down(ID, name);
            let held = active || host.is_key_down(&key);
            let before = std::mem::replace(&mut self.held.lock().unwrap()[i], held);
            // Held, but not a press of this mapping (a modifier was missing, a
            // screen was open): it stays unpressed until let go.
            let pressed = held && !before && active;
            if !pressed && !(before && !held) {
                continue;
            }
            let which = match *name {
                vc::KEY_PTT => vc::Key::PushToTalk,
                vc::KEY_WHISPER => vc::Key::Whisper,
                vc::KEY_MUTE => vc::Key::Mute,
                vc::KEY_DISABLE => vc::Key::Disable,
                _ => {
                    if pressed {
                        vc::menu_open(vc::key_char(&key));
                        if !host.mod_screen_open(ID) {
                            vc::menu_sync(false);
                        }
                    }
                    continue;
                }
            };
            if let Some(line) = vc::key(which, pressed) {
                say(host, &line);
            }
        }
    }

    /// The tick's payloads, settings and chat lines, with the server joined.
    fn voice(&self, host: &mut dyn ClientHost) -> vc::Tick {
        let session = host.client_session();
        // Single player and a LAN host's own world have no address, and a
        // connection being configured again has no level.
        let address = session.client_level().and(session.client_server()).and_then(|server| server.address);
        let Some(address) = address else {
            *self.players.lock().unwrap() = Players::default();
            return vc::tick(None);
        };
        let own = host.local_player().map(|player| player.entity());
        let eye = own.and_then(|own| Some((own, own.eye_position(&*host)?)));
        let listener = eye.and_then(|(own, eye)| Some(vc::mix::Listener { eye, yaw: own.rotation(&*host)?[0] }));
        let players = eye.map_or_else(Vec::new, |(own, eye)| self.players(host, own, eye));
        vc::tick(Some(vc::World { address: &address, listener, players }))
    }
}

#[mod_api::horizon_mod]
impl Hooks for Mod {
    fn register(&self, r: &mut dyn Registrar, _: &RegistrationContext) {
        for spec in settings() {
            // The specs are checked by a test.
            let _ = r.register_setting(spec);
        }
        for (name, label, default) in vc::HOTKEYS {
            r.register_key_mapping(
                KeyRegistration::new(name, default)
                    .label(label)
                    .category("Voice chat")
                    .context(KeyConflictContext::InGame),
            );
        }
        let _ = self.player_kind.set(r.entity_type_key("minecraft:player"));
    }

    fn register_gui_layers(&self, _: &RegistrationContext, event: &mut RegisterGuiLayersEvent<'_>) {
        event.layers.push(GuiLayer { id: LABELS_LAYER.into(), placement: GuiLayerPlacement::BelowAll });
        event.layers.push(GuiLayer { id: HUD_LAYER.into(), placement: GuiLayerPlacement::AboveAll });
    }

    fn register_client_commands(&self, _: &mut dyn ClientHost, event: &mut RegisterClientCommandsEvent<'_>) {
        event.commands.extend(USAGES.map(Command::new));
    }

    fn command(&self, host: &mut dyn ClientHost, event: &mut CommandEvent<'_>) -> Flow {
        let Some(lines) = vc::command(event.command) else { return Flow::Continue };
        for line in lines {
            say(host, &line);
        }
        Flow::Cancel
    }

    fn client_packet(&self, _: &mut dyn ClientHost, event: &mut ClientPacketEvent<'_>) {
        if let Some(payload) = &event.packet.custom_payload {
            vc::payload(&payload.channel, &payload.data);
        }
    }

    fn client_tick_pre(&self, host: &mut dyn ClientHost, _: &mut ClientTickPreEvent) {
        self.loaded.get_or_init(|| load(host));
        if vc::menu_take_close() {
            host.mod_screen_close(ID);
        }
        vc::menu_sync(menu_shown(host));
        // The phone's Voice button.
        if phone::asked_menu() && vc::in_use() && !vc::menu_is_open() {
            vc::menu_open(None);
            if !host.mod_screen_open(ID) {
                vc::menu_sync(false);
            }
        }
        self.keys(host);
        let done = self.voice(host);
        send(host, done.payloads);
        keep(host, done.store, done.servers);
        for line in done.chat {
            say(host, &line);
        }
    }

    fn client_stopping(&self, host: &mut dyn ClientHost, _: &mut ClientStoppingEvent) {
        let done = vc::tick(None);
        keep(host, done.store, done.servers);
    }

    fn setting_changed(&self, host: &mut dyn ClientHost, _: &mut SettingChangedEvent<'_>) {
        vc::load(&|key| host.setting(ID, key));
    }

    // Beside the tick's look, so talking starts with the key and not up to a tick later.
    fn input_key(&self, host: &mut dyn ClientHost, _: &mut InputKeyEvent<'_>) {
        self.keys(host);
    }

    fn mouse_button_post(&self, host: &mut dyn ClientHost, _: &mut MouseButtonPostEvent) {
        self.keys(host);
    }

    /// Takes the status lines' places in the corner, below what other mods put there. The layer
    /// draws them on the next frame, as only this hook has the corners.
    fn render_gui_post(&self, host: &dyn ClientHost, event: &mut RenderGuiPostEvent<'_>) {
        let lines = if host.native_corner_shown(Corner::TopLeft) {
            vc::hud(&binding(host, vc::KEY_PTT))
        } else {
            Vec::new()
        };
        *lock(&self.placed) = lines
            .into_iter()
            .map(|line| {
                let width = event.draw.text_width(&line.text) + 4.0;
                let (x, y) = event.corners.place(Corner::TopLeft, width, 12.0);
                Placed { line, at: [x, y], width }
            })
            .collect();
    }

    fn gui_layer_draw(&self, host: &dyn ClientHost, event: &mut GuiLayerDrawEvent<'_>) {
        let draw = &mut *event.draw;
        match event.layer {
            LABELS_LAYER => {
                let Some(view) = host.camera() else { return };
                let project = |at: [f64; 3]| host.project(at).map(|[x, y, _]| [x, y]);
                let camera = vc::labels::Camera { pos: view.position, project: &project };
                for label in vc::group_labels(&camera, draw.size()) {
                    let w = draw.text_width(&label.text) + 4.0;
                    let [x, y] = [label.at[0] - w / 2.0, label.at[1] - 6.0];
                    draw.fill([x, y, w, 12.0], 0x6000_0000);
                    draw.text(&label.text, [x + 2.0, y + 2.0], 0xFF00_0000 | label.rgb, true);
                }
            }
            HUD_LAYER => {
                for Placed { line, at: [x, y], width } in std::mem::take(&mut *lock(&self.placed)) {
                    draw.fill([x, y, width, 12.0], 0x9000_0000);
                    draw.text(&line.text, [x + 2.0, y + 2.0], 0xFF00_0000 | line.rgb, true);
                }
            }
            _ => {}
        }
    }

    fn screen_render_post(&self, host: &dyn ClientHost, event: &mut ScreenRenderPostEvent<'_>) {
        if !menu_shown(host) {
            return;
        }
        let draw = &mut *event.draw;
        let drawn = vc::menu_draw(draw.size(), event.screen.mouse, &|text| draw.text_width(text));
        for part in drawn {
            match part {
                vc::ui::Draw::Fill(rect, argb) => draw.fill(rect, argb),
                vc::ui::Draw::Text(text, at, rgb, shadow) => draw.text(&text, at, 0xFF00_0000 | rgb, shadow),
            }
        }
    }

    fn screen_mouse_button_pressed_pre(&self, host: &dyn ClientHost, event: &mut ScreenMouseButtonPressedPreEvent<'_>) -> Flow {
        if !menu_shown(host) {
            return Flow::Continue;
        }
        if event.button == 0 {
            vc::menu_click(event.screen.mouse);
        }
        Flow::Cancel
    }

    fn screen_mouse_scrolled_pre(&self, host: &dyn ClientHost, event: &mut ScreenMouseScrolledPreEvent<'_>) -> Flow {
        if !menu_shown(host) {
            return Flow::Continue;
        }
        vc::menu_scroll(event.scroll[1]);
        Flow::Cancel
    }

    fn screen_key_pressed_pre(&self, host: &dyn ClientHost, event: &mut ScreenKeyPressedPreEvent<'_>) -> Flow {
        if !menu_shown(host) {
            return Flow::Continue;
        }
        let menu_key = host.mod_key(ID, vc::KEY_MENU).map(|(key, _)| key).unwrap_or_default();
        vc::menu_key(event.key, event.modifiers & 1 != 0, &menu_key);
        Flow::Cancel
    }

    fn screen_char_typed_pre(&self, host: &dyn ClientHost, event: &mut ScreenCharTypedPreEvent<'_>) -> Flow {
        if !menu_shown(host) {
            return Flow::Continue;
        }
        vc::menu_char(event.c);
        Flow::Cancel
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_setting_has_its_words() {
        for spec in settings() {
            spec.check().unwrap();
            assert!(!spec.label.is_empty() && spec.tooltip.is_some_and(|t| !t.is_empty()), "{}", spec.key);
        }
    }

    /// What the engine keeps, the settings page reads back as the same value.
    #[test]
    fn the_settings_page_reads_what_the_engine_keeps() {
        let ours = vc::Settings {
            mode: vc::net::Mode::Voice,
            muted: true,
            disabled: true,
            volume: 35,
            mic_gain: 500,
            threshold: -127,
            protocol: vc::Protocol::V27,
            hud: false,
            group_labels: false,
        };
        let stored = ours.stored();
        let specs = settings();
        assert_eq!(stored.len(), specs.len());
        for spec in specs {
            let (_, text) = stored.iter().find(|(key, _)| *key == spec.key).unwrap();
            assert_eq!(spec.store(spec.read(Some(text))).as_ref(), Some(text), "{}", spec.key);
        }
    }

    #[test]
    fn payloads_go_out_as_vanilla_frames_them() {
        let packet = custom_payload("voicechat:request_secret", &[0, 0, 0, 20]).unwrap();
        assert_eq!(packet.id.to_string(), "minecraft:custom_payload");
        assert_eq!(packet.body, [&[24][..], b"voicechat:request_secret", &[0, 0, 0, 20]].concat());
    }
}
