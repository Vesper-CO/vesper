# Voice chat

Voice chat on servers that have [Simple Voice Chat](https://modrinth.com/plugin/simple-voice-chat), built into the
game on iPhone, iPad and Android (`ios/horizon/prepare.py` and `android/horizon/prepare.py` copy this folder into
Horizon's source). Unofficial: not made or endorsed by Simple Voice Chat's author.

It is [Horizon Voice Chat](https://github.com/Nirokx/horizon-voice-chat) 2.0.0 by Nirokx (commit `ca2c18f`, MIT, see
`LICENSE`), changed for phones:

- Opus comes from `rusty-opus` (BSD-3-Clause, see `LICENSE-rusty-opus`), as a phone has no
  libopus to load;
- the microphone opens only once the player talks and the phone allowed it, and closes again (`engine/src/audio.rs`);
- Vesper's Talk and Voice buttons drive it (`engine/src/phone.rs`);
- the menu has bigger buttons and keeps its text boxes at the top, clear of the keyboard.

`engine` has no game in it: `cargo test` runs in a copy of that folder on a PC.
