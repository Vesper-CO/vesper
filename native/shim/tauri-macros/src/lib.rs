//! `#[tauri::command]` for the launcher's backend files when they're built into the native app: there is no
//! JavaScript to call them, so the function is kept exactly as written.
use proc_macro::TokenStream;

#[proc_macro_attribute]
pub fn command(_args: TokenStream, item: TokenStream) -> TokenStream { item }
