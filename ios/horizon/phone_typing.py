"""Typing with a phone's keyboard, for both phone builds (ios/horizon and android/horizon prepare.py)."""


def apply(edit, rep):
    # A phone's keyboard sends characters with no key behind them. The game types those into its own
    # screens' boxes, but not into the box of a server's dialog (a login window), so nothing appeared.
    # Over chat they went into the chat line behind the dialog instead.
    edit('crates/horizon-client/src/game.rs', lambda s: rep(s, """                self.screen_text_each(&text, |game, c| {
                    // Err only says no box of the screen takes it.
                    let _ = game.type_chars_into_screen(c);
                });
""", """                self.screen_text_each(&text, |game, c| {
                    // Vesper: a dialog is over every screen, and has its own boxes.
                    if game.dialog_open() {
                        if game.dialog_starts_typing() {
                            game.dialog_type(c);
                        }
                        return;
                    }
                    // Err only says no box of the screen takes it.
                    let _ = game.type_chars_into_screen(c);
                });
"""))
