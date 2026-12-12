//! Vesper's iOS entry into Horizon.
//!
//! The Vesper app (Objective-C) calls `vesper_horizon_main` on the main thread, from a run loop
//! timer, after it set the game's arguments (`_NSGetArgv`) and environment. Horizon's window
//! (winit, patched by `prepare.py`) attaches to the running app and the main run loop runs on
//! inside, so the call does not return while the game runs.
//!
//! Horizon wants a 136 MiB stack on the thread that runs the game; iOS gives the main thread
//! 1 MiB. So the main thread moves onto a stack mapped here first, with a guard page below it.

use std::ffi::c_void;

/// The marker Horizon finds in the binary that runs the game (horizon-game's `main.rs` keeps it).
#[used]
static GAME_IDENTITY: [u8; horizon_game::GAME_IDENTITY.len()] = horizon_game::GAME_IDENTITY;

const STACK_BYTES: usize =
    horizon_guest_stack::GUEST_STACK_BYTES + 2 * horizon_guest_stack::HOST_HEADROOM;

extern "C" fn run_game(_: *mut c_void) {
    // A panic must not unwind out through the stack switch below.
    let ended = std::panic::catch_unwind(|| {
        std::hint::black_box(&GAME_IDENTITY);
        horizon_game::main();
    });
    if ended.is_err() {
        eprintln!("Horizon: the game panicked");
        std::process::abort();
    }
}

/// Runs the game. Returns only if it could not start (1) or if the game ended (0).
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_main() -> i32 {
    // SAFETY: sysconf has no preconditions.
    let page = unsafe { libc::sysconf(libc::_SC_PAGESIZE) }.max(16384) as usize;
    let size = STACK_BYTES + page;
    // SAFETY: a fresh anonymous private mapping; nothing else refers to it.
    let base = unsafe {
        libc::mmap(
            std::ptr::null_mut(),
            size,
            libc::PROT_READ | libc::PROT_WRITE,
            libc::MAP_PRIVATE | libc::MAP_ANON,
            -1,
            0,
        )
    };
    if base == libc::MAP_FAILED {
        eprintln!("Horizon: could not map the game's stack");
        return 1;
    }
    // SAFETY: the lowest page of the mapping above becomes the guard.
    if unsafe { libc::mprotect(base, page, libc::PROT_NONE) } != 0 {
        eprintln!("Horizon: could not guard the game's stack");
        return 1;
    }
    let top = (base as usize + size) & !15;
    // SAFETY: switches sp to the top of the mapping (16-byte aligned, AAPCS64), calls run_game
    // there with x0 = null, and puts sp back from x20, which the callee preserves. The mapping
    // is never unmapped: the game may keep pointers into its stack until the process ends.
    unsafe {
        std::arch::asm!(
            "mov x20, sp",
            "mov sp, {top}",
            "blr {f}",
            "mov sp, x20",
            top = in(reg) top,
            f = in(reg) run_game as extern "C" fn(*mut c_void),
            in("x0") std::ptr::null_mut::<c_void>(),
            out("x20") _,
            clobber_abi("C"),
        );
    }
    0
}
