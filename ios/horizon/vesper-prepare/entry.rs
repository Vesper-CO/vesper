// ---------- "Build on this iPhone": horizon-prepare in the app ----------

/// Prepares the game's resources on the phone, as desktop Vesper runs `horizon-prepare --prepare --server-jar <jar>
/// --minecraft-dir <dir> --output <output> --progress json`: `root` is a writable copy of the preparer's folder
/// (research-lock.json, the exporters), `minecraft` the game files Vesper downloaded from Mojang. The Java steps run in
/// the app's JVM one at a time (VesperJava.m). It needs the jars, the libraries and the asset index only: the asset
/// objects (sounds, languages, fonts, the panorama) may still be downloading, and Vesper puts them in the resources
/// itself afterwards (VesperJavaBuild.m), then asks `vesper_prepare_check`, as `--complete` would. `report` gets each
/// log line (`fraction` < 0) and the fraction done. Returns NULL when it worked, else the error; free it with
/// `vesper_prepare_free`.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_prepare(
    root: *const std::ffi::c_char,
    server_jar: *const std::ffi::c_char,
    minecraft: *const std::ffi::c_char,
    output: *const std::ffi::c_char,
    report: extern "C" fn(f64, *const std::ffi::c_char),
) -> *mut std::ffi::c_char {
    use std::ffi::{CStr, CString};
    use std::path::PathBuf;
    let path = |p: *const std::ffi::c_char| PathBuf::from(unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned());
    let say = |fraction: f64, text: &str| {
        let text = CString::new(text.replace('\0', "")).unwrap_or_default();
        report(fraction, text.as_ptr());
    };
    // One JVM, one step at a time: the phone's memory, and System.out is the JVM's (Host.java).
    unsafe { std::env::set_var("HORIZON_PREPARE_JOBS", "1") };
    let options = horizon_prepare::Options {
        root: path(root),
        import: true,
        minecraft_dir: Some(path(minecraft)),
        server_jar: Some(path(server_jar)),
        java_home: None,
        inputs: Default::default(),
        output: Some(path(output)),
    };
    let log = |line: &str| say(-1.0, line);
    let progress = |fraction: f32| say(f64::from(fraction) * 0.9, "");
    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        horizon_prepare::prepare_with_progress(&options, &log, &progress)?;
        say(1.0, "");
        Ok(())
    }));
    let error = match result {
        Ok(Ok(())) => return std::ptr::null_mut(),
        Ok(Err(e)) => e,
        Err(_) => "The preparer stopped unexpectedly".to_string(),
    };
    CString::new(error.replace('\0', "")).unwrap_or_default().into_raw()
}

/// `--complete`'s check of the resources at `output`: NULL when nothing the game needs is missing, else what is.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_prepare_check(
    root: *const std::ffi::c_char,
    output: *const std::ffi::c_char,
) -> *mut std::ffi::c_char {
    use std::ffi::{CStr, CString};
    use std::path::Path;
    let root = unsafe { CStr::from_ptr(root) }.to_string_lossy().into_owned();
    let output = unsafe { CStr::from_ptr(output) }.to_string_lossy().into_owned();
    let error = match std::panic::catch_unwind(|| horizon_prepare::check(Path::new(&root), Path::new(&output))) {
        Ok(Ok(lacking)) if lacking.is_empty() => return std::ptr::null_mut(),
        Ok(Ok(lacking)) => format!("the resources are not complete: {}", lacking.join("; ")),
        Ok(Err(e)) => e,
        Err(_) => "The check stopped unexpectedly".to_string(),
    };
    CString::new(error.replace('\0', "")).unwrap_or_default().into_raw()
}

#[unsafe(no_mangle)]
pub extern "C" fn vesper_prepare_free(text: *mut std::ffi::c_char) {
    if !text.is_null() {
        drop(unsafe { std::ffi::CString::from_raw(text) });
    }
}
