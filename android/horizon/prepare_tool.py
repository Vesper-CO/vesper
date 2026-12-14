"""Readies a Horizon checkout's horizon-prepare for running on the phone. Run it from the checkout:

    python3 prepare_tool.py

Vesper for Android runs horizon-prepare itself (Java > Set up on this phone): it downloads the player's
Minecraft from Mojang, then prepares the resources the same way desktop Vesper does. Two things differ
on Android:
1. An app may not start programs from its own folder (Android 10+), so Java runs through Android's
   loader, /system/bin/linker64, and gets its temporary folder and home from VESPER_JAVA_OPTIONS
   (Android has no /tmp). horizon-prepare clears JAVA_TOOL_OPTIONS for its JVMs; this sets it again.
2. Rust's std has no file locks on Android; the app runs one preparation at a time.
Each step is skipped when the checkout already has it.
"""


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
    if a not in s:
        assert b in s, 'not found: ' + a[:100]
        return s
    return s.replace(a, b, 1)


def java_command(s):
    s = rep(s, """pub(crate) fn command(program: impl AsRef<OsStr>) -> Command {
    let mut command = Command::new(program);
    for var in JVM_OPTION_VARS {
        command.env_remove(var);
    }
""", """pub(crate) fn command(program: impl AsRef<OsStr>) -> Command {
    // Vesper: an Android app may not run programs from its own folder; Android's loader runs them.
    #[cfg(target_os = "android")]
    let mut command = {
        let mut command = Command::new("/system/bin/linker64");
        command.arg(program.as_ref());
        command
    };
    #[cfg(not(target_os = "android"))]
    let mut command = Command::new(program);
    for var in JVM_OPTION_VARS {
        command.env_remove(var);
    }
    // Vesper: Android has no /tmp; the app names the JVMs' temporary folder and home.
    #[cfg(target_os = "android")]
    if let Some(options) = std::env::var_os("VESPER_JAVA_OPTIONS") {
        command.env("JAVA_TOOL_OPTIONS", options);
    }
""")
    return s


def lock(s):
    return rep(s, """            file.lock().map_err(error)?;
        }
        Err(fs::TryLockError::Error(e)) => return Err(error(e)),
    }
    Ok(PreparationLock(file))""", """            file.lock().map_err(error)?;
        }
        // Vesper: Android's std has no file locks; the app runs one preparation at a time.
        #[cfg(target_os = "android")]
        Err(fs::TryLockError::Error(_)) => {}
        #[cfg(not(target_os = "android"))]
        Err(fs::TryLockError::Error(e)) => return Err(error(e)),
    }
    Ok(PreparationLock(file))""")


edit('crates/horizon-prepare/src/java.rs', java_command)
edit('crates/horizon-prepare/src/lib.rs', lock)
