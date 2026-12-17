//! The few parts of Tauri the launcher's backend uses (sending events, shared state), so `src-tauri/src` builds
//! unchanged into the native app. Events go to one handler that the app sets with `AppHandle::new`.
use std::any::{Any, TypeId};
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

pub use tauri_macros_shim::command;

type Handler = dyn Fn(&str, serde_json::Value) + Send + Sync;

#[derive(Clone)]
pub struct AppHandle {
    emit: Arc<Handler>,
    states: Arc<Mutex<HashMap<TypeId, &'static (dyn Any + Send + Sync)>>>,
}

impl AppHandle {
    /// Managed state lives as long as the app, so it can be held by background tasks too.
    pub fn state_static<T: Send + Sync + 'static>(&self) -> State<'static, T> {
        let any = *self.states.lock().unwrap().get(&TypeId::of::<T>()).expect("state not managed");
        State(any.downcast_ref::<T>().unwrap())
    }

    pub fn new(emit: impl Fn(&str, serde_json::Value) + Send + Sync + 'static) -> Self {
        Self { emit: Arc::new(emit), states: Default::default() }
    }
}

#[derive(Debug)]
pub struct Error(pub String);
impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result { f.write_str(&self.0) }
}
impl std::error::Error for Error {}
pub type Result<T> = std::result::Result<T, Error>;

pub trait Emitter {
    fn emit<S: serde::Serialize + Clone>(&self, event: &str, payload: S) -> Result<()>;
}
impl Emitter for AppHandle {
    fn emit<S: serde::Serialize + Clone>(&self, event: &str, payload: S) -> Result<()> {
        let v = serde_json::to_value(payload).map_err(|e| Error(e.to_string()))?;
        (self.emit)(event, v);
        Ok(())
    }
}

/// State kept for the life of the app (`app.manage(x)`, then `app.state::<X>()`).
pub struct State<'a, T: 'static>(&'a T);
impl<'a, T> State<'a, T> {
    pub fn inner(&self) -> &'a T { self.0 }
}
impl<T> std::ops::Deref for State<'_, T> {
    type Target = T;
    fn deref(&self) -> &T { self.0 }
}
impl<T> Clone for State<'_, T> {
    fn clone(&self) -> Self { State(self.0) }
}

pub trait Manager {
    fn manage<T: Send + Sync + 'static>(&self, value: T) -> bool;
    fn state<T: Send + Sync + 'static>(&self) -> State<'_, T>;
}
impl Manager for AppHandle {
    fn manage<T: Send + Sync + 'static>(&self, value: T) -> bool {
        let leaked: &'static (dyn Any + Send + Sync) = Box::leak(Box::new(value));
        self.states.lock().unwrap().insert(TypeId::of::<T>(), leaked).is_none()
    }
    fn state<T: Send + Sync + 'static>(&self) -> State<'_, T> {
        let any = *self.states.lock().unwrap().get(&TypeId::of::<T>()).expect("state not managed");
        State(any.downcast_ref::<T>().unwrap())
    }
}
