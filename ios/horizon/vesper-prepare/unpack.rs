// Java's files out of the app's java.zip (VesperJavaBuild.m): twelve thousand small files, so on a few threads, with
// the progress and the exact file and reason when one fails. Included by vesper-horizon's lib.rs.

/// Unpacks `zip` into the new folder `out`. `report` gets the files done and how many there are, from any thread;
/// it returns false to stop. The error names the file it was at.
fn unpack_zip(zip: &std::path::Path, out: &std::path::Path, report: &(dyn Fn(usize, usize) -> bool + Sync)) -> Result<usize, String> {
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    let data = std::fs::read(zip).map_err(|e| format!("java.zip can't be read: {e}"))?;
    let open = || zip::ZipArchive::new(std::io::Cursor::new(&data[..])).map_err(|e| format!("java.zip is damaged: {e}"));
    let first = open()?;
    let total = first.len();
    if total == 0 {
        return Err("java.zip is empty".into());
    }
    std::fs::create_dir_all(out).map_err(|e| format!("{}: {e}", out.display()))?;
    let (next, done, stop) = (AtomicUsize::new(0), AtomicUsize::new(0), AtomicBool::new(false));
    let failed = std::sync::Mutex::new(None::<String>);
    let threads = std::thread::available_parallelism().map_or(2, |n| n.get()).clamp(1, 4);
    std::thread::scope(|scope| {
        for _ in 0..threads {
            let archive = first.clone();
            let (next, done, stop, failed) = (&next, &done, &stop, &failed);
            scope.spawn(move || {
                let mut archive = archive;
                while !stop.load(Ordering::Relaxed) {
                    let i = next.fetch_add(1, Ordering::Relaxed);
                    if i >= total {
                        return;
                    }
                    let result = unpack_one(&mut archive, i, out);
                    let n = done.fetch_add(1, Ordering::Relaxed) + 1;
                    if let Err(e) = result {
                        failed.lock().unwrap().get_or_insert(e);
                        stop.store(true, Ordering::Relaxed);
                    } else if !report(n, total) {
                        failed.lock().unwrap().get_or_insert_with(|| "stopped".into());
                        stop.store(true, Ordering::Relaxed);
                    }
                }
            });
        }
    });
    match failed.into_inner().unwrap() {
        Some(e) => Err(e),
        None => Ok(total),
    }
}

fn unpack_one(archive: &mut zip::ZipArchive<std::io::Cursor<&[u8]>>, i: usize, out: &std::path::Path) -> Result<(), String> {
    let mut file = archive.by_index(i).map_err(|e| format!("file {i} of java.zip: {e}"))?;
    let name = file.name().map_or_else(|_| format!("file {i}"), |n| n.into_owned());
    let path = out.join(file.enclosed_name().ok_or_else(|| format!("{name}: not a path inside the folder"))?);
    if file.is_dir() {
        return std::fs::create_dir_all(&path).map_err(|e| format!("{name}: {e}"));
    }
    if let Some(folder) = path.parent() {
        std::fs::create_dir_all(folder).map_err(|e| format!("{name}: {e}"))?;
    }
    let mut to = std::fs::File::create(&path).map_err(|e| format!("{name}: {e}"))?;
    // The reader checks the file's CRC at its end.
    std::io::copy(&mut file, &mut to).map_err(|e| format!("{name}: {e}"))?;
    Ok(())
}

/// `unpack_zip` for the app: null when it worked, else the reason (free it with vesper_prepare_free).
#[unsafe(no_mangle)]
pub extern "C" fn vesper_unpack(
    zip: *const std::ffi::c_char,
    out: *const std::ffi::c_char,
    report: extern "C" fn(done: u32, total: u32) -> bool,
) -> *mut std::ffi::c_char {
    if zip.is_null() || out.is_null() {
        return std::ptr::null_mut();
    }
    // SAFETY: the caller passes NUL-terminated paths that live for the call.
    let (zip, out) = unsafe { (std::ffi::CStr::from_ptr(zip), std::ffi::CStr::from_ptr(out)) };
    let (Ok(zip), Ok(out)) = (zip.to_str(), out.to_str()) else {
        return std::ffi::CString::new("a path that isn't text").unwrap().into_raw();
    };
    let result = std::panic::catch_unwind(|| unpack_zip(zip.as_ref(), out.as_ref(), &|done, total| report(done as u32, total as u32)));
    match result {
        Ok(Ok(_)) => std::ptr::null_mut(),
        Ok(Err(e)) => std::ffi::CString::new(e.replace('\0', " ")).unwrap_or_default().into_raw(),
        Err(_) => std::ffi::CString::new("the unpacker crashed").unwrap().into_raw(),
    }
}
