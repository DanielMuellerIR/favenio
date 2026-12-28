use gtk::gdk;
use std::{ffi::CString, os::unix::ffi::OsStrExt, path::Path};

#[link(name = "fontconfig")]
extern "C" {
    fn FcConfigAppFontAddDir(config: *mut libc::c_void, directory: *const u8) -> libc::c_int;
}

pub fn register_fonts(directory: &Path) {
    if !directory.is_dir() {
        return;
    }
    if let Ok(directory) = CString::new(directory.as_os_str().as_bytes()) {
        // Vor GTK registrieren, damit Pango die Schriften in seiner ersten
        // Schriftkarte sieht. NULL bezeichnet die prozesslokale Konfiguration.
        unsafe {
            FcConfigAppFontAddDir(std::ptr::null_mut(), directory.as_ptr().cast());
        }
    }
}

pub fn apply() {
    if let Some(display) = gdk::Display::default() {
        let css = gtk::CssProvider::new();
        css.load_from_string(
            "* { font-family: 'Geist', sans-serif; }\n\
             .favenio-code, .favenio-code * { font-family: 'Geist Mono', monospace; }",
        );
        gtk::style_context_add_provider_for_display(
            &display,
            &css,
            gtk::STYLE_PROVIDER_PRIORITY_APPLICATION,
        );
    }
}
