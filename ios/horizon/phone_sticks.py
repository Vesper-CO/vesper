"""A controller's sticks after a screen closes, for both phone builds (ios/horizon and android/horizon prepare.py)."""

PAD = 'crates/horizon-client/src/game/interface/pad/mod.rs'


def apply(edit, rep):
    # Horizon ignores a stick that was held when a screen opened or closed until it has been let go: right for a
    # screen opening (a walk must not push the cursor about), but a player who moved the cursor in a chest and closed
    # it with the stick still tilted could not walk until they let go. Back in play the sticks count at once, as the
    # movement keys do.
    def sticks(s):
        s = rep(s, """                self.pad_remember_focus(old.screen);
            }
            self.pad_cancel_inputs(event_loop);
        }
        self.pad.context = Some(context);
""", """                self.pad_remember_focus(old.screen);
            }
            self.pad_cancel_inputs(event_loop);
            self.pad_sticks_back_in_play(context);
        }
        self.pad.context = Some(context);
""")
        s = rep(s, """                    self.pad_remember_focus(old.screen);
                }
                self.pad_cancel_inputs(event_loop);
                self.pad.context = Some(context);
                break;
""", """                    self.pad_remember_focus(old.screen);
                }
                self.pad_cancel_inputs(event_loop);
                self.pad_sticks_back_in_play(context);
                self.pad.context = Some(context);
                break;
""")
        return rep(s, """    pub(super) fn pad_yield_input(&mut self, event_loop: &dyn EventLoopCtl) {
""", """    /// Vesper: a screen closed over play. A stick still tilted walks or looks at once.
    fn pad_sticks_back_in_play(&mut self, context: Context) {
        if context.focused && !context.osk && !context.dialog && !self.pad_in_menu() {
            self.pad.blocked_sticks = [false; 2];
        }
    }

    pub(super) fn pad_yield_input(&mut self, event_loop: &dyn EventLoopCtl) {
""")
    edit(PAD, sticks)
