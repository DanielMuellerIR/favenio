use super::*;
use serde::{Deserialize, Serialize};
use std::io::{self, Read};
use std::os::fd::AsRawFd;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::OpenOptionsExt;

const FILE_LIMIT: u64 = 4 * 1024 * 1024;

#[derive(Default, Deserialize, Serialize)]
#[serde(default)]
struct Library {
    remember_searches: bool,
    searches: Vec<Value>,
    scopes: Vec<Vec<String>>,
}

fn file_path() -> PathBuf {
    std::env::var_os("XDG_STATE_HOME")
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .unwrap_or_else(|| glib::home_dir().join(".local/state"))
        .join("Favenio/search-library.json")
}

fn load() -> io::Result<Library> {
    let file = match std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NONBLOCK | libc::O_NOFOLLOW)
        .open(file_path())
    {
        Ok(file) => file,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(Library::default()),
        Err(error) => return Err(error),
    };
    if !file.metadata()?.is_file() {
        return Err(io::Error::other(tr(
            "Ungültige Verlaufsdatei.",
            "Invalid history file.",
        )));
    }
    let mut bytes = Vec::new();
    file.take(FILE_LIMIT + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > FILE_LIMIT {
        return Err(io::Error::other(tr(
            "Verlaufsdatei zu groß.",
            "History file is too large.",
        )));
    }
    Ok(serde_json::from_slice(&bytes)?)
}

fn change(mutate: impl FnOnce(&mut Library) -> bool) -> Result<(), String> {
    let write = || -> Result<(), Box<dyn std::error::Error>> {
        let path = file_path();
        std::fs::create_dir_all(path.parent().unwrap())?;
        let lock = std::fs::OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(false)
            .mode(0o600)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(path.with_extension("lock"))?;
        if unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
            return Err(io::Error::last_os_error().into());
        }
        let mut library = load()?;
        if mutate(&mut library) {
            let bytes = serde_json::to_vec(&library)?;
            if bytes.len() as u64 > FILE_LIMIT {
                return Err(io::Error::other(tr(
                    "Verlaufsdatei zu groß.",
                    "History file is too large.",
                ))
                .into());
            }
            gio::File::for_path(path).replace_contents(
                &bytes,
                None,
                false,
                gio::FileCreateFlags::PRIVATE,
                None::<&gio::Cancellable>,
            )?;
        }
        Ok(())
    };
    write().map_err(|error| error.to_string())
}

pub(super) struct PreviousSearch {
    configuration: Configuration,
    recording: Option<String>,
    path_filter: String,
    context_filter: Option<results::ContextFilter>,
}

impl PreviousSearch {
    fn restore_filters(&self, ui: &Ui) {
        ui.results.path_filter.set_text(&self.path_filter);
        ui.set_context_filter(self.context_filter.clone());
    }
}

impl Ui {
    pub(super) fn previous_search(&self, configuration: Configuration) -> PreviousSearch {
        let count = self.all_hits.borrow().len();
        let recording = if self.ended.get()
            && count <= favenio_core::recording::MAXIMUM_HITS
            && self
                .model
                .result_state(self.result_order(&self.run.borrow()))
                .is_ok_and(|state| state.count == count as u64)
        {
            let indices: Vec<_> = self
                .selected_rows()
                .iter()
                .filter_map(|row| row.borrow::<Value>()["index"].as_u64())
                .collect();
            self.model
                .call(json!({"operation":"captureRecording","indices":indices}))
                .ok()
                .and_then(|value| value["data"].as_str().map(str::to_owned))
        } else {
            None
        };
        PreviousSearch {
            configuration,
            recording,
            path_filter: self.results.path_filter.text().to_string(),
            context_filter: self.results.context_filter.borrow().clone(),
        }
    }

    pub(super) fn remember_search(&self, configuration: &Configuration) {
        if !load().is_ok_and(|library| library.remember_searches) {
            return;
        }
        let value = json!(configuration);
        if let Err(error) = change(|library| {
            if !library.remember_searches || library.searches.first() == Some(&value) {
                return false;
            }
            library.searches.retain(|entry| *entry != value);
            library.searches.insert(0, value);
            library.searches.truncate(24);
            true
        }) {
            eprintln!(
                "{} {error}",
                tr(
                    "Verlauf konnte nicht gespeichert werden.",
                    "Could not save search history."
                )
            );
        }
    }

    pub(super) fn show_history(self: &Rc<Self>) {
        let window = gtk::Window::builder()
            .title(tr("Suchverlauf", "Search History"))
            .transient_for(&self.window)
            .modal(true)
            .default_width(590)
            .default_height(420)
            .build();
        let body = column();
        body.set_margin_start(12);
        body.set_margin_end(12);
        body.set_margin_top(12);
        body.set_margin_bottom(12);
        let library = match load() {
            Ok(library) => library,
            Err(error) => {
                self.status.set_text(&error.to_string());
                return;
            }
        };
        let enabled = gtk::CheckButton::with_label(tr(
            "Neue Suchen im Verlauf speichern",
            "Save New Searches in History",
        ));
        enabled.set_active(library.remember_searches);
        body.append(&enabled);
        let search_list = gtk::ListBox::new();
        let searches = Rc::new(RefCell::new(library.searches));
        for config in searches.borrow().iter() {
            let mode = config["options"]
                .as_array()
                .into_iter()
                .flatten()
                .find(|option| option["name"] == "mode")
                .and_then(|option| option["value"].as_str())
                .unwrap_or("name");
            let title = match mode {
                "content" => tr("Inhalt", "Content"),
                "metadata" => tr("Metadaten", "Metadata"),
                "document" => tr("Dokumenttext", "Document Text"),
                _ => tr("Name", "Name"),
            };
            let query = config["pattern"]
                .as_str()
                .filter(|s| !s.is_empty())
                .unwrap_or(tr("Nur Filter", "Filters Only"));
            let row = label(&format!("{title} · {query}"));
            row.set_tooltip_text(Some(&strings(&config["roots"]).join("\n")));
            row.set_ellipsize(gtk::pango::EllipsizeMode::End);
            search_list.append(&row);
        }
        body.append(
            &gtk::ScrolledWindow::builder()
                .child(&search_list)
                .vexpand(true)
                .build(),
        );
        let actions = row();
        let resumable = self
            .previous_searches
            .borrow()
            .last()
            .is_some_and(|search| search.recording.is_some());
        let prior = gtk::Button::with_label(if resumable {
            tr("Vorherigen Suchstand öffnen", "Open Previous Results")
        } else {
            tr("Vorherige Suche ausführen", "Run Previous Search")
        });
        prior.set_sensitive(!self.previous_searches.borrow().is_empty());
        let restore = gtk::Button::with_label(tr("Anfrage übernehmen", "Restore Search"));
        let clear = gtk::Button::with_label(tr("Verlauf leeren …", "Clear History…"));
        clear.set_sensitive(!searches.borrow().is_empty());
        actions.append(&prior);
        actions.append(&restore);
        actions.append(&clear);
        body.append(&actions);
        let issue = label("");
        issue.set_wrap(true);
        body.append(&issue);

        let feedback = issue.clone();
        let updating = Rc::new(std::cell::Cell::new(false));
        enabled.connect_toggled(move |check| {
            if updating.get() {
                return;
            }
            let active = check.is_active();
            if let Err(error) = change(|library| {
                library.remember_searches = active;
                true
            }) {
                feedback.set_text(&error);
                updating.set(true);
                check.set_active(!active);
                updating.set(false);
            }
        });
        let ui = Rc::downgrade(self);
        let dialog = window.clone();
        let feedback = issue.clone();
        prior.connect_clicked(move |_| {
            let Some(ui) = ui.upgrade() else { return };
            let Some(previous) = ui.previous_searches.borrow_mut().pop() else {
                return;
            };
            if let Some(recording) = &previous.recording {
                match ui
                    .model
                    .call(json!({"operation":"openRecording","data":recording}))
                {
                    Ok(value) => {
                        ui.install_recording(value);
                        previous.restore_filters(&ui);
                        dialog.close();
                    }
                    Err(error) => {
                        ui.previous_searches.borrow_mut().push(previous);
                        feedback.set_text(&error);
                    }
                }
                return;
            }
            ui.apply_configuration(&json!(previous.configuration));
            ui.replaying_search.set(true);
            let result = ui.start_with_reference(None);
            ui.replaying_search.set(false);
            if let Err(error) = result {
                ui.previous_searches.borrow_mut().push(previous);
                feedback.set_text(&error);
            } else {
                previous.restore_filters(&ui);
                dialog.close();
            }
        });
        let ui = Rc::downgrade(self);
        let dialog = window.clone();
        let list = search_list.clone();
        let entries = searches.clone();
        restore.connect_clicked(move |_| {
            if let (Some(ui), Some(row)) = (ui.upgrade(), list.selected_row()) {
                if let Some(config) = entries.borrow().get(row.index() as usize) {
                    ui.apply_configuration(config);
                    dialog.close();
                    ui.query.grab_focus();
                }
            }
        });
        let dialog = window.clone();
        clear.connect_clicked(move |button| {
            let clear = button.clone();
            let list = search_list.clone();
            let feedback = issue.clone();
            let entries = searches.clone();
            gtk::AlertDialog::builder()
                .message(tr("Suchverlauf leeren?", "Clear Search History?"))
                .buttons([tr("Abbrechen", "Cancel"), tr("Leeren", "Clear")])
                .cancel_button(0)
                .default_button(0)
                .build()
                .choose(Some(&dialog), None::<&gio::Cancellable>, move |answer| {
                    if answer != Ok(1) {
                        return;
                    }
                    match change(|library| {
                        library.searches.clear();
                        true
                    }) {
                        Ok(()) => {
                            entries.borrow_mut().clear();
                            while let Some(row) = list.first_child() {
                                list.remove(&row);
                            }
                            clear.set_sensitive(false);
                        }
                        Err(error) => feedback.set_text(&error),
                    }
                });
        });
        window.set_child(Some(&body));
        window.present();
    }
}

fn encode_scope(paths: &[PathBuf]) -> Vec<String> {
    paths
        .iter()
        .map(|path| base64::engine::general_purpose::STANDARD.encode(path.as_os_str().as_bytes()))
        .collect()
}

fn decode_scope(encoded: &[String]) -> Option<Vec<PathBuf>> {
    let paths = encoded
        .iter()
        .map(|path| {
            base64::engine::general_purpose::STANDARD
                .decode(path)
                .ok()
                .map(|bytes| PathBuf::from(std::ffi::OsString::from_vec(bytes)))
        })
        .collect::<Option<Vec<_>>>()?;
    locations::valid(&paths).then_some(paths)
}

pub(super) fn scope_favorites(
    body: &gtk::Box,
    editor: &gtk::TextView,
    native: &locations::NativeRoots,
    issue: &gtk::Label,
) {
    let controls = row();
    let menu = gtk::MenuButton::builder()
        .label(tr("Favoriten", "Favorites"))
        .build();
    let save =
        gtk::Button::with_label(tr("Bereiche als Favorit merken", "Save Scopes as Favorite"));
    controls.append(&menu);
    controls.append(&save);
    body.append(&controls);
    let list = column();
    let popup = gtk::Popover::new();
    popup.set_child(Some(
        &gtk::ScrolledWindow::builder()
            .max_content_height(260)
            .propagate_natural_height(true)
            .child(&list)
            .build(),
    ));
    menu.set_popover(Some(&popup));
    let entry = editor.clone();
    let roots = native.clone();
    let feedback = issue.clone();
    let weak = popup.downgrade();
    popup.connect_show(move |_| {
        let Some(popup) = weak.upgrade() else { return };
        while let Some(row) = list.first_child() {
            list.remove(&row);
        }
        let library = match load() {
            Ok(library) => library,
            Err(error) => {
                list.append(&label(&error.to_string()));
                return;
            }
        };
        if library.scopes.is_empty() {
            list.append(&label(tr(
                "Keine Favoriten gespeichert.",
                "No favorites saved.",
            )));
        }
        for encoded in library.scopes {
            let Some(paths) = decode_scope(&encoded) else {
                continue;
            };
            let display = paths
                .iter()
                .map(|path| display_os_path(path.as_os_str()).into_owned())
                .collect::<Vec<_>>()
                .join("\n");
            let choose = gtk::Button::with_label(&display.replace('\n', " · "));
            choose.set_hexpand(true);
            choose.set_tooltip_text(Some(&display));
            if let Some(label) = choose.child().and_downcast::<gtk::Label>() {
                label.set_max_width_chars(42);
                label.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
            }
            let line = row();
            let remove = gtk::Button::from_icon_name("window-close-symbolic");
            remove.set_tooltip_text(Some(tr("Favorit entfernen", "Remove Favorite")));
            let e = entry.clone();
            let n = roots.clone();
            let p = popup.downgrade();
            choose.connect_clicked(move |_| {
                e.buffer().set_text(&display);
                *n.borrow_mut() = Some((display.clone(), paths.clone()));
                if let Some(p) = p.upgrade() {
                    p.popdown();
                }
            });
            let feedback = feedback.clone();
            let p = popup.downgrade();
            remove.connect_clicked(move |_| {
                if let Err(error) = change(|library| {
                    library.scopes.retain(|item| *item != encoded);
                    true
                }) {
                    feedback.set_text(&error);
                }
                if let Some(p) = p.upgrade() {
                    p.popdown();
                }
            });
            line.append(&choose);
            line.append(&remove);
            list.append(&line);
        }
    });
    let editor = editor.clone();
    let native = native.clone();
    let feedback = issue.clone();
    save.connect_clicked(move |_| {
        let paths = locations::paths(&editor, &native);
        if !locations::valid(&paths) {
            feedback.set_text(tr(
                "Zuerst gültige Suchbereiche eingeben.",
                "First enter valid search scopes.",
            ));
            return;
        }
        let encoded = encode_scope(&paths);
        match change(|library| {
            library.scopes.retain(|item| *item != encoded);
            library.scopes.insert(0, encoded);
            library.scopes.truncate(32);
            true
        }) {
            Ok(()) => feedback.set_text(tr("Favorit gespeichert.", "Favorite saved.")),
            Err(error) => feedback.set_text(&error),
        }
    });
}
