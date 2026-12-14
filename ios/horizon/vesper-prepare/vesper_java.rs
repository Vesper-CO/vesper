//! Vesper for iOS: the Java steps run in the app's own JVM (ios/jdk/host, Host.java), because iOS starts no
//! processes. Takes worker.rs's place on iOS (prepare.py), with the same `Worker`, and `run` for java.rs.
use crate::*;
use std::ffi::{c_char, CStr, CString};
use std::os::fd::AsRawFd;

extern "C" {
    // Vesper's (VesperJava.m). Each returns NULL when it worked, else an error to free with vesper_java_free.
    fn vesper_java_run(args: *const c_char, cwd: *const c_char, log: *const c_char, code: *mut i32) -> *mut c_char;
    fn vesper_java_worker_start(
        classes: *const c_char,
        classpath: *const c_char,
        cwd: *const c_char,
        log: *const c_char,
        id: *mut i32,
    ) -> *mut c_char;
    fn vesper_java_worker_task(
        id: i32,
        cwd: *const c_char,
        log: *const c_char,
        main: *const c_char,
        args: *const c_char,
    ) -> *mut c_char;
    fn vesper_java_worker_end(id: i32);
    fn vesper_java_free(text: *mut c_char);
    fn fcntl(fd: i32, cmd: i32, ...) -> i32;
}

const F_GETPATH: i32 = 50;

fn c(text: &str) -> CString {
    CString::new(text.replace('\0', "")).unwrap()
}

fn path(p: &Path) -> CString {
    c(&p.to_string_lossy())
}

fn strings(values: &[String]) -> CString {
    let list = Value::Array(values.iter().cloned().map(Value::Str).collect());
    c(&pyjson::dumps(&list, &pyjson::COMPACT))
}

/// The error the app returned, freed.
fn error(raw: *mut c_char) -> Option<String> {
    if raw.is_null() {
        return None;
    }
    let text = unsafe { CStr::from_ptr(raw) }.to_string_lossy().into_owned();
    unsafe { vesper_java_free(raw) };
    Some(text)
}

/// Where an open log file is (the JVM appends to it by name).
fn file_path(file: &fs::File) -> Result<PathBuf, String> {
    let mut buf = vec![0u8; 1024];
    if unsafe { fcntl(file.as_raw_fd(), F_GETPATH, buf.as_mut_ptr()) } == -1 {
        return Err("Can't find the log file".into());
    }
    let end = buf.iter().position(|b| *b == 0).unwrap_or(buf.len());
    Ok(PathBuf::from(String::from_utf8_lossy(&buf[..end]).into_owned()))
}

/// `java <args>` in `cwd`, its output appended to `log`, as `java::Jdk::java` runs it on a computer.
pub(crate) fn run(args: &[String], cwd: Option<&Path>, log: &fs::File) -> Result<(), String> {
    let log = file_path(log)?;
    let cwd = cwd.map(Path::to_path_buf).unwrap_or_else(std::env::temp_dir);
    let mut code = 0;
    if let Some(e) = error(unsafe {
        vesper_java_run(strings(args).as_ptr(), path(&cwd).as_ptr(), path(&log).as_ptr(), &mut code)
    }) {
        return Err(e);
    }
    match code {
        0 => Ok(()),
        n => Err(format!("java failed (exit status: {n})")),
    }
}

/// An exporter worker (PrepareWorker's loop, run by Host.java): one per side, as on a computer.
pub(crate) struct Worker {
    id: i32,
    dir: PathBuf,
}

impl Worker {
    pub(crate) fn new(run: &Run, name: &str, classes: &Path, cp: &str) -> Result<Self, String> {
        let log = run.local.join(format!("{name}-worker.log"));
        let mut id = 0;
        if let Some(e) = error(unsafe {
            vesper_java_worker_start(
                path(classes).as_ptr(),
                c(cp).as_ptr(),
                path(&run.local).as_ptr(),
                path(&log).as_ptr(),
                &mut id,
            )
        }) {
            return Err(format!("{e}; its log: {}", log.display()));
        }
        Ok(Self { id, dir: run.local.clone() })
    }

    pub(crate) fn run(&mut self, main: &str, args: &[String], log: &Path) -> Result<(), String> {
        match error(unsafe {
            vesper_java_worker_task(
                self.id,
                path(&self.dir).as_ptr(),
                path(log).as_ptr(),
                c(main).as_ptr(),
                strings(args).as_ptr(),
            )
        }) {
            None => Ok(()),
            Some(e) => Err(format!("Exporter {main} failed: {e}")),
        }
    }
}

impl Drop for Worker {
    fn drop(&mut self) {
        unsafe { vesper_java_worker_end(self.id) };
    }
}
