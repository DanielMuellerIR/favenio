use std::{
    env,
    process::Command,
    sync::atomic::{AtomicU8, Ordering},
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Language {
    En,
    De,
}

const OVERRIDE_AUTO: u8 = 0;
const OVERRIDE_EN: u8 = 1;
const OVERRIDE_DE: u8 = 2;

static LANGUAGE_OVERRIDE: AtomicU8 = AtomicU8::new(OVERRIDE_AUTO);

pub fn set_language_override(language: Option<Language>) {
    let value = match language {
        None => OVERRIDE_AUTO,
        Some(Language::En) => OVERRIDE_EN,
        Some(Language::De) => OVERRIDE_DE,
    };
    LANGUAGE_OVERRIDE.store(value, Ordering::Relaxed);
}

pub fn parse_language_code(code: &str) -> Option<Language> {
    let trimmed = code.trim();
    if trimmed.is_empty() {
        return None;
    }
    let primary = trimmed.split(['_', '-', '.', '@']).next()?;
    if primary.eq_ignore_ascii_case("de") {
        Some(Language::De)
    } else if primary.eq_ignore_ascii_case("en") {
        Some(Language::En)
    } else {
        None
    }
}

pub fn locale_is_german(
    favenio_lang: Option<&str>,
    language: Option<&str>,
    lc_all: Option<&str>,
    lc_messages: Option<&str>,
    lang: Option<&str>,
) -> bool {
    if let Some(explicit) = favenio_lang.and_then(parse_language_code) {
        return explicit == Language::De;
    }
    [
        language.map(|value| value.trim().split(':').next().unwrap_or("")),
        lc_all,
        lc_messages,
        lang,
    ]
    .into_iter()
    .flatten()
    .map(str::trim)
    .find(|value| !value.is_empty())
    .unwrap_or("")
    .split(['_', '-', '.', '@'])
    .next()
    .is_some_and(|code| code.eq_ignore_ascii_case("de"))
}

pub fn current_language() -> Language {
    match LANGUAGE_OVERRIDE.load(Ordering::Relaxed) {
        OVERRIDE_EN => return Language::En,
        OVERRIDE_DE => return Language::De,
        _ => {}
    }
    if locale_is_german(
        env::var("FAVENIO_LANG").ok().as_deref(),
        env::var("LANGUAGE").ok().as_deref(),
        env::var("LC_ALL").ok().as_deref(),
        env::var("LC_MESSAGES").ok().as_deref(),
        env::var("LANG").ok().as_deref(),
    ) {
        Language::De
    } else {
        Language::En
    }
}

pub fn is_german() -> bool {
    current_language() == Language::De
}

pub fn lang_code() -> &'static str {
    if is_german() {
        "de"
    } else {
        "en"
    }
}

pub fn tr<'a>(de: &'a str, en: &'a str) -> &'a str {
    if is_german() {
        de
    } else {
        en
    }
}

pub fn apply_language_env(command: &mut Command) {
    command.env("FAVENIO_LANG", lang_code());
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn explicit_override_wins_over_posix_locales() {
        assert!(locale_is_german(
            Some("de"),
            Some("en_US:en"),
            Some("en_US.UTF-8"),
            None,
            Some("en_US.UTF-8"),
        ));
        assert!(!locale_is_german(
            Some("en"),
            Some("de_DE:de"),
            Some("de_DE.UTF-8"),
            None,
            Some("de_DE.UTF-8"),
        ));
    }

    #[test]
    fn posix_locale_resolution_defaults_to_english() {
        assert!(locale_is_german(None, Some("de_AT:en"), None, None, None));
        assert!(!locale_is_german(None, Some("fr:de"), None, None, None));
        assert!(locale_is_german(
            None,
            None,
            Some("de_DE.UTF-8"),
            None,
            Some("en_US.UTF-8")
        ));
        assert!(locale_is_german(
            None,
            None,
            None,
            Some("de-CH"),
            Some("C.UTF-8")
        ));
        assert!(!locale_is_german(None, None, None, None, Some("C.UTF-8")));
        assert!(!locale_is_german(None, None, None, None, None));
        assert!(locale_is_german(None, Some(" "), None, None, Some("de_DE")));
        assert!(locale_is_german(
            None,
            Some(":en"),
            Some("de_AT"),
            None,
            None
        ));
        assert!(locale_is_german(
            None,
            Some("de :en"),
            None,
            None,
            Some("en")
        ));
        assert!(!locale_is_german(Some("-de"), None, None, None, Some("en")));
    }
}
