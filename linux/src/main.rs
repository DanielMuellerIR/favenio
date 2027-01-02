mod active_filters;
mod archive_storage;
mod column_layout;
mod control;
mod criteria;
mod decoder;
mod drag;
mod evidence;
mod files;
mod folder_comparison;
use favenio_core::{
    handoff::quick as handoff,
    hit::display_os_path,
    i18n::{apply_language_env, is_german, tr},
};
mod locations;
mod menus;
mod model;
mod model_search;
mod render;
mod results;
mod saved_results;
mod search_library;
mod search_state;
mod thumbnails;
mod tools;
mod typography;
use base64::Engine;
use gtk::{gdk, gio, glib, prelude::*};
use model::Model;
use model_search::{Configuration, ResultOrder, SearchOption};
use serde_json::{json, Value};
use std::os::unix::ffi::OsStringExt;
use std::{cell::RefCell, path::PathBuf, rc::Rc, time::Duration};

const SEARCH_MODES: [&str; 4] = ["name", "content", "metadata", "document"];
const SEARCH_SCOPES: [&str; 3] = ["both", "files", "dirs"];
const SORT_KEYS: [&str; 10] = [
    "name",
    "size",
    "path",
    "type",
    "modified",
    "created",
    "dims",
    "finderTags",
    "finderComment",
    "arrival",
];

struct Ui {
    window: gtk::ApplicationWindow,
    model: Model,
    quick: bool,
    root_confirmed: std::cell::Cell<bool>,
    query: gtk::SearchEntry,
    roots: gtk::TextView,
    roots_button: gtk::Button,
    search_button: gtk::Button,
    filters_expander: gtk::Expander,
    active_filters: active_filters::ActiveFilters,
    mode: gtk::DropDown,
    only: gtk::DropDown,
    checks: Vec<(&'static str, gtk::CheckButton)>,
    encoding: gtk::DropDown,
    encodings: Vec<String>,
    metadata_field: gtk::DropDown,
    metadata_fields: Vec<String>,
    filters: Vec<(&'static str, gtk::Entry)>,
    date_values: std::collections::BTreeMap<String, Rc<RefCell<Option<Value>>>>,
    date_labels: std::collections::BTreeMap<String, gtk::Entry>,
    date_signature: RefCell<String>,
    terms: gtk::TextView,
    excludes: gtk::TextView,
    criteria: RefCell<Option<Value>>,
    criteria_enabled: gtk::CheckButton,
    results: results::ResultView,
    evidence: evidence::EvidencePane,
    status: gtk::Label,
    states: search_state::SearchState,
    inputs_dirty: std::cell::Cell<bool>,
    criteria_changed: std::cell::Cell<bool>,
    evidence_identity: RefCell<Option<String>>,
    evidence_occurrence: std::cell::Cell<u64>,
    evidence_load: RefCell<Option<String>>,
    evidence_at_end: std::cell::Cell<bool>,
    last_evidence_check: RefCell<std::time::Instant>,
    rebuilding: std::cell::Cell<bool>,
    run: RefCell<Option<String>>,
    report: RefCell<Option<Value>>,
    report_text: RefCell<String>,
    actions: RefCell<std::collections::HashMap<String, (String, Value)>>,
    preview_window: RefCell<Option<gtk::Window>>,
    all_hits: RefCell<Vec<glib::BoxedAnyObject>>,
    collapsed: RefCell<std::collections::HashSet<String>>,
    projection_dirty: std::cell::Cell<bool>,
    arrival_prefix: std::cell::Cell<bool>,
    last_projection: RefCell<std::time::Instant>,
    ended: std::cell::Cell<bool>,
    run_state: RefCell<String>,
    warning_count: std::cell::Cell<u64>,
    control: RefCell<Option<control::Server>>,
    retained_options: RefCell<Vec<Value>>,
    root_identity: RefCell<Option<(String, Vec<PathBuf>)>>,
    preview_jobs: RefCell<Vec<files::PreviewJob>>,
    preview_lease: RefCell<Option<String>>,
    preview_docked_id: RefCell<Option<String>>,
    thumbnails: RefCell<thumbnails::Thumbnails>,
    preview_epoch: std::cell::Cell<u64>,
    preview_page: std::cell::Cell<u64>,
    drag_waiting: RefCell<std::collections::HashSet<String>>,
    drag_results: RefCell<std::collections::HashMap<String, Value>>,
    suppress_quick: std::cell::Cell<bool>,
    quick_epoch: std::cell::Cell<u64>,
    quick_timer: RefCell<Option<glib::SourceId>>,
    last_configuration: RefCell<Option<Configuration>>,
    previous_searches: RefCell<Vec<search_library::PreviousSearch>>,
    saved_results: RefCell<Vec<Value>>,
    replaying_search: std::cell::Cell<bool>,
    initial_selection: RefCell<std::collections::HashSet<String>>,
}
fn text(view: &gtk::TextView) -> String {
    let b = view.buffer();
    b.text(&b.start_iter(), &b.end_iter(), false).to_string()
}
fn lines(view: &gtk::TextView) -> Vec<String> {
    text(view)
        .lines()
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect()
}
fn label(value: &str) -> gtk::Label {
    gtk::Label::builder().label(value).xalign(0.0).build()
}
fn row() -> gtk::Box {
    gtk::Box::new(gtk::Orientation::Horizontal, 8)
}
fn column() -> gtk::Box {
    gtk::Box::new(gtk::Orientation::Vertical, 8)
}
fn editor(height: i32) -> (gtk::ScrolledWindow, gtk::TextView) {
    let view = gtk::TextView::builder()
        .wrap_mode(gtk::WrapMode::WordChar)
        .build();
    view.add_css_class("favenio-code");
    let scroll = gtk::ScrolledWindow::builder()
        .min_content_height(height)
        .child(&view)
        .hexpand(true)
        .build();
    (scroll, view)
}
fn strings(value: &Value) -> Vec<String> {
    value
        .as_array()
        .map(|a| {
            a.iter()
                .filter_map(|v| v.as_str().map(str::to_owned))
                .collect()
        })
        .unwrap_or_default()
}
impl Ui {
    fn search_mode(&self) -> &'static str {
        SEARCH_MODES
            .get(self.mode.selected() as usize)
            .copied()
            .unwrap_or("name")
    }
    fn options(&self) -> Vec<SearchOption> {
        let mode = self.search_mode();
        let scope = SEARCH_SCOPES
            .get(self.only.selected() as usize)
            .copied()
            .unwrap_or("both");
        let mut out = vec![
            SearchOption::new("mode", mode),
            SearchOption::new("only", scope),
            SearchOption::new("encoding", self.selected_encoding()),
        ];
        for (key, control) in &self.checks {
            if (active_filters::is_ocr(key) && mode != "document")
                || (*key == "fuzzy-name" && (!control.is_active() || !control.is_sensitive()))
            {
                continue;
            }
            out.push(SearchOption::new(
                key,
                if control.is_active() { "1" } else { "0" },
            ));
        }
        for (key, control) in &self.filters {
            if self.date_values.iter().any(|(field, value)| {
                key.starts_with(&(field.to_owned() + "-")) && value.borrow().is_some()
            }) {
                continue;
            }
            if !control.text().is_empty() {
                out.push(SearchOption::new(key, control.text().to_string()));
            }
        }
        for value in lines(&self.terms) {
            out.push(SearchOption::new("term", value));
        }
        for value in lines(&self.excludes) {
            out.push(SearchOption::new("exclude", value));
        }
        if self.criteria_enabled.is_active() {
            if let Some(tree) = self.criteria.borrow().as_ref() {
                out.push(SearchOption::new("criteria", tree.to_string()));
            }
        }
        let dates: std::collections::BTreeMap<_, _> = self
            .date_values
            .iter()
            .filter_map(|(field, value)| value.borrow().clone().map(|value| (field.clone(), value)))
            .collect();
        if !dates.is_empty() {
            out.push(SearchOption::new(
                "date-ranges",
                json!({"schemaVersion":1,"ranges":dates}).to_string(),
            ));
        }
        let continuation = self
            .retained_options
            .borrow()
            .iter()
            .any(|v| v["name"] == "__continuation");
        out.extend(self.retained_options.borrow().iter().filter_map(|option| {
            let name = option["name"].as_str()?;
            let value = option["value"].as_str()?;
            (["finder-metadata", "local-only"].contains(&name)
                || (name == "field" && mode == "metadata")
                || (continuation && name == "date-reference-time"))
                .then(|| SearchOption::new(name, value))
        }));
        out
    }
    fn selected_encoding(&self) -> &str {
        self.encodings
            .get(self.encoding.selected() as usize)
            .map(String::as_str)
            .unwrap_or("utf-8")
    }
    fn sort_key(&self) -> &'static str {
        SORT_KEYS
            .get(self.results.sorting.selected() as usize)
            .copied()
            .unwrap_or("name")
    }
    fn result_order<'a>(&self, run: &'a Option<String>) -> ResultOrder<'a> {
        ResultOrder {
            run_id: run.as_deref().unwrap_or(""),
            sort: self.sort_key(),
            ascending: self.results.ascending.is_active(),
        }
    }
    fn search_inputs_changed(self: &Rc<Self>) {
        self.inputs_dirty.set(true);
        if !self.quick || self.suppress_quick.get() {
            return;
        }
        if self.query.text().trim().is_empty() {
            let mut config = self.configuration();
            config.pattern.clear();
            config.continuation = None;
            if self.model.validate_search(config).is_err() {
                let _ = self.model.call(json!({"operation":"clear"}));
                self.reset_search_state();
                self.ended.set(true);
                self.refresh_search_button();
                *self.run_state.borrow_mut() = "idle".into();
                self.status.set_text(tr(
                    "Suchmuster oder positiven Filter eingeben.",
                    "Enter a search pattern or a positive filter.",
                ));
                return;
            }
        }
        self.cancel_quick_timer();
        let epoch = self.quick_epoch.get();
        let weak = Rc::downgrade(self);
        let timer = glib::timeout_add_local_once(Duration::from_millis(600), move || {
            let Some(ui) = weak.upgrade() else { return };
            ui.quick_timer.borrow_mut().take();
            if ui.quick_epoch.get() != epoch {
                return;
            }
            let mut config = ui.configuration();
            config.continuation = None;
            if ui.last_configuration.borrow().as_ref() == Some(&config) {
                return;
            }
            ui.start();
        });
        *self.quick_timer.borrow_mut() = Some(timer);
    }
    fn cancel_quick_timer(&self) {
        self.quick_epoch.set(self.quick_epoch.get() + 1);
        if let Some(timer) = self.quick_timer.borrow_mut().take() {
            timer.remove();
        }
    }

    fn refresh_search_button(&self) {
        let ended = self.ended.get();
        let title = if ended {
            tr("Suchen", "Search")
        } else {
            tr("Stopp", "Stop")
        };
        if self.search_button.label().as_deref() == Some(title) {
            return;
        }
        self.search_button.set_label(title);
        if ended {
            self.search_button.add_css_class("suggested-action");
        } else {
            self.search_button.remove_css_class("suggested-action");
        }
    }

    fn reset_search_state(&self) {
        self.cancel_quick_timer();
        self.run.borrow_mut().take();
        self.last_configuration.borrow_mut().take();
        self.criteria_changed.set(false);
        self.reset_transient_actions();
        self.results.store.remove_all();
        self.results.path_filter.set_text("");
        self.results.context_filter.borrow_mut().take();
        self.results.context_filter_button.set_visible(false);
        self.all_hits.borrow_mut().clear();
        self.arrival_prefix.set(true);
        self.collapsed.borrow_mut().clear();
        self.projection_dirty.set(false);
        self.warning_count.set(0);
        self.report.borrow_mut().take();
        self.report_text.borrow_mut().clear();
        self.evidence.text.buffer().set_text("");
    }
    fn reset_transient_actions(&self) {
        self.preview_epoch.set(self.preview_epoch.get() + 1);
        if let Some(window) = self.preview_window.borrow_mut().take() {
            window.close();
        }
        self.preview_jobs.borrow_mut().clear();
        self.dismiss_docked_preview();
        self.preview_lease.borrow_mut().take();
        self.actions.borrow_mut().clear();
        *self.thumbnails.borrow_mut() = Default::default();
        self.evidence_load.borrow_mut().take();
        self.evidence_identity.borrow_mut().take();
        self.initial_selection.borrow_mut().clear();
    }
    fn start(&self) {
        let _ = self.start_with_reference(None);
    }
    fn start_with_reference(&self, reference: Option<&Value>) -> Result<(), String> {
        if !self.root_confirmed.get() {
            let error = tr(
                "Zuerst einen Suchbereich wählen.",
                "Choose a search scope first.",
            )
            .to_owned();
            self.status.set_text(&error);
            return Err(error);
        }
        let mut snapshot = self.configuration();
        let mut request = snapshot.clone();
        snapshot.continuation = None;
        request.pattern = self.query.text().trim().to_owned();
        let previous = if self.replaying_search.get() {
            None
        } else {
            self.last_configuration
                .borrow()
                .clone()
                .filter(|previous| *previous != snapshot)
                .map(|previous| self.previous_search(previous))
        };
        self.retained_options
            .borrow_mut()
            .retain(|v| v["name"] != "__continuation");
        match self.model.start(
            request,
            self.quick,
            self.evidence.enabled.is_active(),
            reference,
        ) {
            Ok(run_id) => {
                self.reset_search_state();
                self.results.column_layout.apply(self.result_layout_mode());
                if let Some(previous) = previous {
                    let mut searches = self.previous_searches.borrow_mut();
                    searches.push(previous);
                    if searches.len() > 16 {
                        searches.remove(0);
                    }
                }
                self.remember_search(&snapshot);
                *self.last_configuration.borrow_mut() = Some(snapshot);
                self.ended.set(false);
                self.refresh_search_button();
                *self.run_state.borrow_mut() = "running".into();
                *self.run.borrow_mut() = Some(run_id);
                self.status.set_text(tr("Suche läuft …", "Searching…"));
                Ok(())
            }
            Err(error) => {
                self.status.set_text(&error);
                Err(error)
            }
        }
    }
    fn poll(self: &Rc<Self>) {
        let result = self.model.poll(self.run.borrow().as_deref().unwrap_or(""));
        let Ok(events) = result else { return };
        for mut event in events {
            match event["kind"].as_str() {
                Some("batch") => {
                    if let Some(Value::Array(hits)) = event.get_mut("hits").map(Value::take) {
                        self.all_hits
                            .borrow_mut()
                            .extend(hits.into_iter().map(glib::BoxedAnyObject::new));
                        self.projection_dirty.set(true);
                    }
                    let count = self.all_hits.borrow().len();
                    let progress = event["progress"]
                        .as_str()
                        .unwrap_or(tr("Suche läuft …", "Searching…"));
                    self.status.set_text(&if is_german() {
                        format!("{count} Treffer · {progress}")
                    } else {
                        format!("{count} hits · {progress}")
                    });
                }
                Some("finish") => {
                    self.ended.set(true);
                    self.projection_dirty.set(true);
                    let state = event["state"].as_str().unwrap_or("failed");
                    self.warning_count
                        .set(event["warnings"].as_u64().unwrap_or(0));
                    *self.run_state.borrow_mut() = match state {
                        "finished" => {
                            if self.warning_count.get() == 0 {
                                "completed"
                            } else {
                                "warnings"
                            }
                        }
                        "limitReached" => "cancelled",
                        other => other,
                    }
                    .to_owned();
                    let description = match state {
                        "finished" => tr("Suche beendet", "Search finished"),
                        "cancelled" => tr("Abgebrochen · unvollständig", "Cancelled · incomplete"),
                        "limitReached" => tr(
                            "20-Treffer-Grenze · Alle in Favenio öffnen",
                            "20-hit limit · Open all in Favenio",
                        ),
                        _ => event["error"]
                            .as_str()
                            .unwrap_or(tr("Suche fehlgeschlagen", "Search failed")),
                    };
                    let count = event["count"]
                        .as_u64()
                        .unwrap_or(self.all_hits.borrow().len() as u64);
                    let warnings = &event["warnings"];
                    let summary = if is_german() {
                        format!("{count} Treffer · {description} · {warnings} Warnungen")
                    } else {
                        format!("{count} hits · {description} · {warnings} warnings")
                    };
                    self.status
                        .set_text(event["emptyResultText"].as_str().unwrap_or(&summary));
                    *self.report.borrow_mut() = event.get("report").cloned();
                    *self.report_text.borrow_mut() = event["reportText"]
                        .as_str()
                        .unwrap_or(description)
                        .to_owned();
                }
                Some("materialized") => {
                    if let Some(id) = event["actionID"].as_str() {
                        if self.drag_waiting.borrow().contains(id) {
                            self.drag_results.borrow_mut().insert(id.to_owned(), event);
                            continue;
                        }
                    }
                    if self.thumbnail_ready(&event) {
                        continue;
                    }
                    let id = event["actionID"].as_str().unwrap_or("");
                    if let Some((action, hit)) = self.actions.borrow_mut().remove(id) {
                        if action == "preview"
                            && hit["_epoch"].as_u64() != Some(self.preview_epoch.get())
                        {
                            let _ = self
                                .model
                                .call(json!({"operation":"release","actionID":id}));
                            continue;
                        }
                        let path = event["path"].as_str().map(PathBuf::from).or_else(|| {
                            event["pathBytes"]
                                .as_str()
                                .and_then(|s| {
                                    base64::engine::general_purpose::STANDARD.decode(s).ok()
                                })
                                .map(|b| PathBuf::from(std::ffi::OsString::from_vec(b)))
                        });
                        if let Some(path) = path {
                            self.file_action(&action, &hit, &path);
                            if action == "preview" {
                                *self.preview_lease.borrow_mut() = Some(id.to_owned());
                                continue;
                            }
                        } else {
                            let issue = event["error"].as_str().unwrap_or(tr(
                                "Dateiaktion abgebrochen.",
                                "File action cancelled.",
                            ));
                            self.status.set_text(issue);
                            if action == "preview" && self.evidence.enabled.is_active() {
                                self.docked_notice(issue);
                            }
                        }
                        let _ = self
                            .model
                            .call(json!({"operation":"release","actionID":id}));
                    }
                }
                Some("preview") => self.preview_event(&event),
                Some("handoffIssue") => self.status.set_text(event["text"].as_str().unwrap_or("")),
                Some("filtered") => {
                    self.arrival_prefix.set(false);
                    self.projection_dirty.set(true);
                    if let Some(e) = event["error"].as_str() {
                        self.status.set_text(e);
                    }
                }
                Some("duplicateProgress") => self.status.set_text(&if is_german() {
                    format!(
                        "Dubletten: {} / {} · {} Bytes gelesen",
                        event["done"], event["total"], event["readBytes"]
                    )
                } else {
                    format!(
                        "Duplicates: {} / {} · {} bytes read",
                        event["done"], event["total"], event["readBytes"]
                    )
                }),
                Some("duplicateResult") => self.show_duplicates(&event),
                Some("duplicateError") => {
                    self.status.set_text(event["error"].as_str().unwrap_or(tr(
                        "Dublettenprüfung fehlgeschlagen.",
                        "Duplicate check failed.",
                    )))
                }
                _ => {}
            }
        }
        if self.projection_dirty.get()
            && (self.ended.get()
                || self.last_projection.borrow().elapsed() >= Duration::from_millis(500))
        {
            self.projection_dirty.set(false);
            self.refresh_streaming_results();
            *self.last_projection.borrow_mut() = std::time::Instant::now();
        }
        self.poll_previews();
        self.poll_thumbnails();
        if self.sync_dates() {
            self.search_inputs_changed();
        }
        if self.inputs_dirty.get() {
            self.refresh_scope_caption();
            self.refresh_active_filters();
        }
        self.refresh_search_button();
        self.refresh_search_state();
        if self.evidence.enabled.is_active()
            && self.last_evidence_check.borrow().elapsed() > Duration::from_secs(1)
        {
            *self.last_evidence_check.borrow_mut() = std::time::Instant::now();
            if let Some(hit) = self.selected().first() {
                if let Err(error) = self
                    .model
                    .call(json!({"operation":"previewStatus","raw":hit["raw"]}))
                {
                    self.evidence.text.buffer().set_text(&error);
                }
            }
        }
    }
    fn sync_dates(&self) -> bool {
        let dates: std::collections::BTreeMap<_, _> = self
            .date_values
            .iter()
            .map(|(k, v)| (k.clone(), v.borrow().clone()))
            .collect();
        let signature = json!(dates).to_string();
        if *self.date_signature.borrow() == signature {
            return false;
        }
        *self.date_signature.borrow_mut() = signature;
        for (field, value) in &self.date_values {
            let value = value.borrow();
            for (key, entry) in &self.filters {
                if key.starts_with(&(field.to_owned() + "-")) {
                    entry.set_sensitive(value.is_none());
                }
            }
            if let Some(label) = self.date_labels.get(field) {
                let caption = value
                    .as_ref()
                    .map(|value| {
                        if value["kind"] == "relative" {
                            format!(
                                "{} · {}",
                                criteria::preset_label(value["preset"].as_str().unwrap_or("")),
                                value["timeZone"].as_str().unwrap_or("")
                            )
                        } else {
                            let lower = value["lower"].as_str().unwrap_or("");
                            let upper = value["upper"].as_str().unwrap_or("");
                            if is_german() {
                                format!("{lower} bis {upper}")
                            } else {
                                format!("{lower} to {upper}")
                            }
                        }
                    })
                    .unwrap_or_default();
                if label.text() != caption {
                    label.set_text(&caption);
                }
            }
        }
        true
    }
    fn refresh_scope_caption(&self) {
        let root_text = text(&self.roots);
        let roots = self
            .root_identity
            .borrow()
            .as_ref()
            .filter(|(display, _)| *display == root_text)
            .map(|(_, paths)| {
                paths
                    .iter()
                    .map(|path| display_os_path(path.as_os_str()).into_owned())
                    .collect::<Vec<_>>()
            })
            .unwrap_or_else(|| lines(&self.roots));
        let caption = if roots.len() == 1 {
            let name = std::path::Path::new(&roots[0])
                .file_name()
                .and_then(|name| name.to_str())
                .unwrap_or("/");
            format!("{name} …")
        } else if is_german() {
            format!("{} Bereiche …", roots.len())
        } else {
            format!("{} scopes…", roots.len())
        };
        if self.roots_button.label().as_deref() != Some(&caption) {
            self.roots_button.set_label(&caption);
            if let Some(label) = self.roots_button.child().and_downcast::<gtk::Label>() {
                label.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
                label.set_max_width_chars(24);
            }
        }
        let tooltip = roots.join("\n");
        if self.roots_button.tooltip_text().as_deref() != Some(&tooltip) {
            self.roots_button.set_tooltip_text(Some(&tooltip));
        }
    }
    fn selected_rows(&self) -> Vec<glib::BoxedAnyObject> {
        let selection = self.results.selection.selection();
        let Some((remaining, first)) = gtk::BitsetIter::init_first(&selection) else {
            return Vec::new();
        };
        std::iter::once(first)
            .chain(remaining)
            .filter_map(|index| self.results.store.item(index).and_downcast())
            .filter(|row: &glib::BoxedAnyObject| row.borrow::<Value>()["kind"] != "group")
            .collect()
    }
    fn selected(&self) -> Vec<Value> {
        self.selected_rows()
            .iter()
            .map(|row| row.borrow::<Value>().clone())
            .collect()
    }
    fn act(self: &Rc<Self>, action: &str) {
        let selected = self.selected();
        self.act_hits(selected, action);
    }

    fn act_hits(self: &Rc<Self>, selected: Vec<Value>, action: &str) {
        if selected.is_empty() {
            self.status
                .set_text(tr("Zuerst einen Treffer auswählen.", "Select a hit first."));
            return;
        }
        if action == "bookmark" {
            self.add_saved_results(selected);
            return;
        }
        if action == "reveal-source" {
            for hit in &selected {
                if let Some(path) = hit["pathBytes"]
                    .as_str()
                    .and_then(|value| base64::engine::general_purpose::STANDARD.decode(value).ok())
                    .map(|bytes| PathBuf::from(std::ffi::OsString::from_vec(bytes)))
                {
                    self.file_action("reveal", hit, &path);
                }
            }
            return;
        }
        if action == "copy" {
            let byte_identity = selected.iter().any(|hit| {
                let raw = serde_json::from_str::<Value>(hit["raw"].as_str().unwrap_or(""))
                    .unwrap_or(Value::Null);
                let hit = raw.get("hit").unwrap_or(&raw);
                std::iter::once(&hit["filesystemPathBytes"])
                    .chain(hit["archiveMemberBytes"].as_array().into_iter().flatten())
                    .filter_map(|value| value.as_str())
                    .filter_map(|value| {
                        base64::engine::general_purpose::STANDARD.decode(value).ok()
                    })
                    .any(|bytes| std::str::from_utf8(&bytes).is_err())
            });
            let key = if byte_identity { "raw" } else { "path" };
            self.window.clipboard().set_text(
                &selected
                    .iter()
                    .filter_map(|hit| hit[key].as_str())
                    .collect::<Vec<_>>()
                    .join(if byte_identity { "" } else { "\n" }),
            );
            if byte_identity {
                self.status.set_text(tr(
                    "Namen mit ungültigem UTF-8 wurden als verlustfreie JSONL-Identitäten kopiert.",
                    "Names with invalid UTF-8 were copied as lossless JSONL identities.",
                ));
            }
            return;
        }
        if action == "remove" {
            let _=self.model.call(json!({"operation":"remove","indices":selected.iter().filter_map(|v|v["index"].as_u64()).collect::<Vec<_>>()}));
            self.refresh_projection();
            return;
        }
        if action == "preview" {
            self.preview_epoch.set(self.preview_epoch.get() + 1);
            if self.evidence.enabled.is_active() {
                *self.preview_docked_id.borrow_mut() =
                    selected[0]["id"].as_str().map(str::to_owned);
                self.evidence.notebook.set_current_page(Some(0));
                self.docked_notice(tr("Vorschau wird geladen …", "Loading preview…"));
            }
        }
        for mut hit in selected
            .into_iter()
            .take(if action == "preview" { 1 } else { usize::MAX })
        {
            if action == "preview" {
                hit["_epoch"] = json!(self.preview_epoch.get());
                if self.preview_page.get() > 0 {
                    hit["documentPosition"]["page"] = json!(self.preview_page.get());
                }
            }
            if hit["openable"] != true {
                self.status.set_text(tr(
                    "Ordner innerhalb von Archiven lassen sich nicht als Datei öffnen.",
                    "Folders inside archives cannot be opened as files.",
                ));
                continue;
            }
            match self
                .model
                .call(json!({"operation":"materialize","raw":hit["raw"],"cache":action=="preview"}))
            {
                Ok(result) => {
                    if let Some(id) = result["actionID"].as_str() {
                        self.actions
                            .borrow_mut()
                            .insert(id.to_owned(), (action.to_owned(), hit));
                    }
                }
                Err(error) => self.status.set_text(&error),
            }
        }
    }
    fn show_report(&self) {
        let dialog = gtk::Window::builder()
            .title(tr("Suchbericht", "Search Report"))
            .transient_for(&self.window)
            .default_width(700)
            .default_height(500)
            .build();
        let view = gtk::TextView::builder()
            .editable(false)
            .wrap_mode(gtk::WrapMode::WordChar)
            .build();
        let report_text = self.report_text.borrow();
        view.buffer().set_text(if report_text.is_empty() {
            tr(
                "Für diesen Suchstand ist kein Suchbericht verfügbar.",
                "No search report is available for this search state.",
            )
        } else {
            &report_text
        });
        dialog.set_child(Some(&gtk::ScrolledWindow::builder().child(&view).build()));
        dialog.present();
    }
    fn apply_scope_paths(self: &Rc<Self>, display: String, paths: Vec<PathBuf>) {
        let suppressed = self.suppress_quick.replace(true);
        self.roots.buffer().set_text(&display);
        *self.root_identity.borrow_mut() = Some((display, paths));
        self.root_confirmed.set(true);
        self.refresh_scope_caption();
        self.suppress_quick.set(suppressed);
        self.search_inputs_changed();
    }
    fn choose_root(self: &Rc<Self>) {
        let dialog = gtk::Window::builder()
            .title(tr("Suchbereiche bearbeiten", "Edit Search Scopes"))
            .modal(true)
            .transient_for(&self.window)
            .default_width(680)
            .default_height(360)
            .build();
        let body = column();
        body.set_margin_top(12);
        body.set_margin_bottom(12);
        body.set_margin_start(12);
        body.set_margin_end(12);
        body.append(&label(tr(
            "Dateien und Ordner · ein absoluter Pfad je Zeile · höchstens 16 Bereiche",
            "Files and folders · one absolute path per line · at most 16 scopes",
        )));
        let (scroll, editor) = editor(180);
        editor.buffer().set_text(&text(&self.roots));
        body.append(&scroll);
        let native = Rc::new(RefCell::new(self.root_identity.borrow().clone()));
        let actions = row();
        let folder = gtk::Button::with_label(tr("Ordner hinzufügen …", "Add Folders…"));
        let files = gtk::Button::with_label(tr("Dateien hinzufügen …", "Add Files…"));
        let apply = gtk::Button::with_label(tr("Übernehmen", "Apply"));
        actions.append(&folder);
        actions.append(&files);
        actions.append(&apply);
        body.append(&actions);
        let issue = label("");
        issue.set_wrap(true);
        body.append(&issue);
        search_library::scope_favorites(&body, &editor, &native, &issue);
        locations::populate(&body, &editor, &native);
        for (button, folders) in [(folder, true), (files, false)] {
            let editor = editor.clone();
            let n = native.clone();
            let parent = dialog.clone();
            button.connect_clicked(move |_| {
                let editor = editor.clone();
                let n = n.clone();
                let selected = move |result: Result<gio::ListModel, glib::Error>| {
                    if let Ok(list) = result {
                        let paths = (0..list.n_items())
                            .filter_map(|index| {
                                list.item(index)
                                    .and_downcast::<gio::File>()
                                    .and_then(|file| file.path())
                            })
                            .collect();
                        locations::append(&editor, &n, paths);
                    }
                };
                let chooser = gtk::FileDialog::new();
                if folders {
                    chooser.select_multiple_folders(
                        Some(&parent),
                        None::<&gio::Cancellable>,
                        selected,
                    );
                } else {
                    chooser.open_multiple(Some(&parent), None::<&gio::Cancellable>, selected);
                }
            });
        }
        let weak = Rc::downgrade(self);
        let d = dialog.clone();
        apply.connect_clicked(move |_| {
            if let Some(ui) = weak.upgrade() {
                let paths = locations::paths(&editor, &native);
                if !locations::valid(&paths) {
                    issue.set_text(tr(
                        "Ein bis 16 verschiedene absolute Bereiche angeben, höchstens 4096 Bytes je Pfad.",
                        "Enter 1 to 16 distinct absolute scopes, at most 4096 bytes per path.",
                    ));
                    return;
                }
                ui.apply_scope_paths(text(&editor), paths);
                d.close();
            }
        });
        dialog.set_child(Some(&body));
        dialog.present();
    }
    fn handoff(&self) {
        let Ok(executable) = std::env::current_exe() else {
            return;
        };
        let config = match self.model.call(json!({"operation":"handoff"})) {
            Ok(value) => value["configuration"].clone(),
            Err(e) => {
                self.status.set_text(&e);
                return;
            }
        };
        let selected = self
            .selected()
            .iter()
            .filter_map(|h| h["id"].as_str().map(str::to_owned))
            .collect::<Vec<_>>();
        let path = match handoff::write(json!({"configuration":config,"selection":selected})) {
            Ok(path) => path,
            Err(error) => {
                self.status.set_text(&error);
                return;
            }
        };
        let mut command = std::process::Command::new(executable);
        command.arg("--configuration-file").arg(&path);
        apply_language_env(&mut command);
        match command.spawn() {
            Ok(_) => {}
            Err(e) => {
                let _ = std::fs::remove_file(path);
                self.status.set_text(&e.to_string());
            }
        }
    }
}
fn build(
    app: &gtk::Application,
    model: Model,
    quick: bool,
    directory: PathBuf,
    configuration: Option<Value>,
    needs_scope: bool,
) -> Rc<Ui> {
    let icon_name = if quick {
        "org.favenio.Quick"
    } else {
        "org.favenio.Main"
    };
    if let (Some(display), Ok(folder)) = (gdk::Display::default(), executable_folder()) {
        gtk::IconTheme::for_display(&display).add_search_path(folder.join("icons"));
    }
    let window = gtk::ApplicationWindow::builder()
        .application(app)
        .icon_name(icon_name)
        .title(if quick { "FavenioQuick" } else { "Favenio" })
        .default_width(if quick { 700 } else { 1180 })
        .default_height(if quick { 600 } else { 800 })
        .build();
    let body = column();
    let margin = 12;
    body.set_margin_top(margin);
    body.set_margin_bottom(margin);
    body.set_margin_start(margin);
    body.set_margin_end(margin);
    let top = row();
    let search_button = gtk::Button::with_label(tr("Suchen", "Search"));
    search_button.add_css_class("suggested-action");
    let query = gtk::SearchEntry::builder()
        .placeholder_text(tr("Suchen", "Search"))
        .hexpand(true)
        .search_delay(if quick { 0 } else { 600 })
        .build();
    query.update_property(&[gtk::accessible::Property::Label(tr(
        "Suchmuster",
        "Search Pattern",
    ))]);
    let choose = gtk::Button::with_label(tr("Bereiche …", "Scopes…"));
    top.append(&search_button);
    top.append(&query);
    top.append(&choose);
    let history = gtk::Button::with_label(tr("Verlauf", "History"));
    top.append(&history);
    let saved = gtk::Button::with_label(tr("Merkliste", "Saved Results"));
    top.append(&saved);
    body.append(&top);
    let controls = gtk::Grid::builder()
        .column_spacing(12)
        .row_spacing(6)
        .build();
    let only = gtk::DropDown::from_strings(&[
        tr("Dateien & Ordner", "Files & Folders"),
        tr("Dateien", "Files"),
        tr("Ordner", "Folders"),
    ]);
    let mode = gtk::DropDown::from_strings(&[
        tr("Name", "Name"),
        tr("Inhalt", "Content"),
        tr("Metadaten", "Metadata"),
        tr("Dokumenttext", "Document Text"),
    ]);
    let quick_modes = row();
    let additional_modes = column();
    let modes_popover = gtk::Popover::new();
    modes_popover.set_child(Some(&additional_modes));
    let more_modes = gtk::MenuButton::builder()
        .label(tr("Weitere Ziele", "More Targets"))
        .tooltip_text(tr("Weitere Suchziele", "More Search Targets"))
        .popover(&modes_popover)
        .build();
    if quick {
        let choices = row();
        choices.set_spacing(0);
        choices.add_css_class("linked");
        let name = gtk::ToggleButton::with_label(tr("Name", "Name"));
        let content = gtk::ToggleButton::with_label(tr("Inhalt", "Content"));
        content.set_group(Some(&name));
        choices.append(&name);
        choices.append(&content);
        quick_modes.append(&choices);
        quick_modes.append(&more_modes);
        let mode_labels = [
            tr("Metadaten", "Metadata"),
            tr("Dokumenttext", "Document Text"),
        ];
        for (index, label) in mode_labels.into_iter().enumerate() {
            let item = gtk::Button::with_label(label);
            item.add_css_class("flat");
            let mode = mode.clone();
            let popup = modes_popover.clone();
            item.connect_clicked(move |_| {
                mode.set_selected(index as u32 + 2);
                popup.popdown();
            });
            additional_modes.append(&item);
        }
        for (index, button) in [name.clone(), content.clone()].into_iter().enumerate() {
            let mode = mode.clone();
            button.connect_toggled(move |button| {
                if button.is_active() {
                    mode.set_selected(index as u32);
                }
            });
        }
        name.set_active(true);
        mode.connect_selected_notify(move |mode| {
            let selected = mode.selected();
            name.set_active(selected == 0);
            content.set_active(selected == 1);
            let title = selected
                .checked_sub(2)
                .and_then(|i| mode_labels.get(i as usize))
                .copied()
                .unwrap_or(tr("Weitere Ziele", "More Targets"));
            more_modes.set_label(title);
        });
    } else {
        controls.attach(&only, 0, 0, 1, 1);
        controls.attach(&mode, 1, 0, 1, 1);
    }
    let filters_body = column();
    let quick_options = row();
    if quick {
        let type_row = row();
        type_row.append(&label(tr("Objekte", "Objects")));
        type_row.append(&only);
        filters_body.append(&type_row);
    }
    let mut checks = Vec::new();
    for (index, (key, title, active)) in [
        (
            "archives",
            tr("Archive einbeziehen", "Search Archives"),
            true,
        ),
        ("hidden", tr("Unsichtbare", "Hidden"), false),
        ("exact", tr("Genauer Name", "Exact Name"), false),
        ("regex", "Regex", false),
        ("case", tr("Groß/klein beachten", "Case Sensitive"), false),
    ]
    .into_iter()
    .enumerate()
    {
        let c = gtk::CheckButton::with_label(title);
        c.set_active(active);
        if quick {
            if key == "archives" {
                quick_modes.append(&c);
            } else {
                quick_options.append(&c);
            }
        } else {
            controls.attach(&c, index as i32 + 2, 0, 1, 1);
        }
        checks.push((key, c));
    }
    if quick {
        body.append(&quick_modes);
        filters_body.append(&quick_options);
    } else {
        body.append(&controls);
    }
    let fuzzy = gtk::CheckButton::with_label(tr("Ähnliche Namen", "Similar Names"));
    fuzzy.set_tooltip_text(Some(tr(
        "Toleriert Tippfehler bei einer Namenssuche mit mindestens drei Zeichen.",
        "Allows typos in a name search of at least three characters.",
    )));
    filters_body.append(&fuzzy);
    checks.push(("fuzzy-name", fuzzy));
    let tools = row();
    let criteria_enabled =
        gtk::CheckButton::with_label(tr("Zusätzliche Kriterien", "Additional Criteria"));
    let edit_criteria = gtk::Button::with_label(tr("Bearbeiten …", "Edit…"));
    let report = gtk::Button::with_label(tr("Suchbericht …", "Search Report…"));
    let handoff = gtk::Button::with_label(tr("Alle in Favenio ↗", "Open All in Favenio ↗"));
    handoff.set_visible(quick);
    tools.append(&criteria_enabled);
    tools.append(&edit_criteria);
    tools.append(&report);
    if quick {
        filters_body.append(&tools);
    } else {
        body.append(&tools);
    }
    let (roots_scroll, roots) = editor(50);
    if !needs_scope {
        roots
            .buffer()
            .set_text(&display_os_path(directory.as_os_str()));
    }
    filters_body.append(&label(tr(
        "Suchdateien und -ordner · ein absoluter Pfad je Zeile",
        "Search files and folders · one absolute path per line",
    )));
    filters_body.append(&roots_scroll);
    let grid = gtk::Grid::builder()
        .column_spacing(12)
        .row_spacing(8)
        .build();
    let dimensions = gtk::Grid::builder()
        .column_spacing(12)
        .row_spacing(8)
        .build();
    let mut filters = Vec::new();
    for (i, (key, (de, en))) in active_filters::FIELDS.into_iter().enumerate() {
        let title = tr(de, en);
        let e = gtk::Entry::new();
        let cell = column();
        let caption = label(title);
        caption.set_mnemonic_widget(Some(&e));
        cell.append(&caption);
        cell.append(&e);
        let columns = if quick { 2 } else { 4 };
        let (target, index) = if i < 4 {
            (&dimensions, i)
        } else {
            (&grid, i - 4)
        };
        target.attach(
            &cell,
            (index % columns) as i32,
            (index / columns) as i32,
            1,
            1,
        );
        filters.push((key, e));
    }
    filters_body.append(
        &gtk::Expander::builder()
            .label(tr("Bildmaße", "Image Dimensions"))
            .child(&dimensions)
            .build(),
    );
    filters_body.append(&grid);
    let mut date_values = std::collections::BTreeMap::new();
    let mut date_labels = std::collections::BTreeMap::new();
    for (field, title) in [
        ("modified", tr("Geändert", "Modified")),
        ("created", tr("Erstellt", "Created")),
    ] {
        let line = row();
        let value = Rc::new(RefCell::new(None));
        let calendar = gtk::Button::with_label(&if is_german() {
            format!("{title}: Kalender …")
        } else {
            format!("{title}: Calendar…")
        });
        let raw = gtk::Button::with_label(tr("Rohe ISO-Eingabe", "Raw ISO Input"));
        let caption = gtk::Entry::builder()
            .editable(false)
            .hexpand(true)
            .placeholder_text(tr("Kein Kalenderbereich", "No calendar range"))
            .build();
        line.append(&calendar);
        line.append(&caption);
        line.append(&raw);
        filters_body.append(&line);
        let v = value.clone();
        let e = caption.clone();
        calendar.connect_clicked(move |_| criteria::date_dialog(&v, &e));
        let v = value.clone();
        let e = caption.clone();
        raw.connect_clicked(move |_| {
            *v.borrow_mut() = None;
            e.set_text("");
        });
        date_values.insert(field.to_owned(), value);
        date_labels.insert(field.to_owned(), caption);
    }
    let encodings = vec![
        "utf-8",
        "auto",
        "utf-16-le",
        "utf-16-be",
        "windows-1252",
        "iso-8859-1",
        "mac-roman",
    ]
    .into_iter()
    .map(str::to_owned)
    .collect::<Vec<_>>();
    let encoding = gtk::DropDown::from_strings(&[
        "UTF-8",
        tr("BOM-Automatik", "Auto (BOM)"),
        "UTF-16 LE",
        "UTF-16 BE",
        "Windows-1252",
        "ISO-8859-1",
        "Mac Roman",
    ]);
    let er = row();
    er.append(&label(tr("Textkodierung", "Text Encoding")));
    er.append(&encoding);
    filters_body.append(&er);
    let (ts, terms) = editor(44);
    filters_body.append(&label(tr(
        "Weitere Begriffe (UND) · ein Begriff je Zeile",
        "Additional Terms (AND) · one term per line",
    )));
    filters_body.append(&ts);
    let (es, excludes) = editor(44);
    filters_body.append(&label(tr(
        "Ausschlüsse · ein Muster je Zeile",
        "Exclusions · one pattern per line",
    )));
    filters_body.append(&es);
    let extras = row();
    for (key, title) in [
        (
            "literal-wildcards",
            tr("Platzhalter wörtlich", "Literal Wildcards"),
        ),
        ("ocr", tr("Bild-OCR (DE/EN)", "Image OCR (DE/EN)")),
        ("pdf-ocr", tr("Scan-PDF-OCR", "Scanned PDF OCR")),
        ("pptx-ocr", tr("PPTX-Bild-OCR", "PPTX Image OCR")),
    ] {
        let c = gtk::CheckButton::with_label(title);
        extras.append(&c);
        checks.push((key, c));
    }
    filters_body.append(&extras);
    let catalog = model
        .call(json!({"operation":"catalog"}))
        .unwrap_or(Value::Null);
    let metadata_fields = strings(&catalog["metadataFields"]);
    let mut field_names = vec![tr("Alle Metadatenfelder", "All Metadata Fields").to_owned()];
    field_names.extend(metadata_fields.clone());
    let metadata_field =
        gtk::DropDown::from_strings(&field_names.iter().map(String::as_str).collect::<Vec<_>>());
    filters_body.append(&metadata_field);
    let platform_note = label(tr(
        "Finder-Tags/-Kommentare und die garantierte Cloud-Nachladesperre sind unter Linux nicht verfügbar.",
        "Finder tags/comments and guaranteed cloud-download blocking are not available on Linux.",
    ));
    platform_note.set_wrap(true);
    platform_note.add_css_class("dim-label");
    filters_body.append(&platform_note);
    let expander = gtk::Expander::builder()
        .label(tr("Weitere Suchfilter", "More Search Filters"))
        .child(
            &gtk::ScrolledWindow::builder()
                .child(&filters_body)
                .max_content_height(340)
                .propagate_natural_height(true)
                .hscrollbar_policy(gtk::PolicyType::Automatic)
                .vscrollbar_policy(gtk::PolicyType::Automatic)
                .build(),
        )
        .build();
    let active_filters = active_filters::ActiveFilters::new();
    body.append(&active_filters.scroll);
    body.append(&expander);
    let results = results::ResultView::new(quick);
    if quick {
        let toolbar = row();
        let menu = gtk::Popover::new();
        menu.set_child(Some(&results.group_controls));
        toolbar.append(
            &gtk::MenuButton::builder()
                .label(tr("Trefferansicht", "Results View"))
                .popover(&menu)
                .build(),
        );
        toolbar.append(&results.path_filter);
        toolbar.append(&results.context_filter_button);
        toolbar.append(&handoff);
        body.append(&toolbar);
    } else {
        let toolbar = row();
        toolbar.append(&results.path_filter);
        toolbar.append(&results.context_filter_button);
        toolbar.append(&results.group_controls);
        body.append(&toolbar);
    }
    let states = search_state::SearchState::new();
    body.append(&states.banner);
    let result_overlay = gtk::Overlay::new();
    result_overlay.set_vexpand(true);
    result_overlay.set_child(Some(&results.stack));
    result_overlay.add_overlay(&states.empty);

    let action_row = gtk::Grid::builder()
        .column_spacing(6)
        .row_spacing(6)
        .build();
    let mut action_buttons = Vec::new();
    let secondary_actions = column();
    for (index, (action, title)) in [
        ("open", tr("Öffnen", "Open")),
        ("preview", tr("Vorschau · Leertaste", "Preview · Space")),
        (
            "reveal",
            tr("Im Dateimanager zeigen", "Show in File Manager"),
        ),
        ("copy", tr("Pfad kopieren", "Copy Path")),
        ("remove", tr("Aus Liste entfernen", "Remove from List")),
        ("trash", tr("Papierkorb", "Trash")),
        ("open-with", tr("Öffnen mit …", "Open With…")),
        (
            "bookmark",
            tr("Auf Merkliste setzen", "Add to Saved Results"),
        ),
    ]
    .into_iter()
    .enumerate()
    {
        let b = gtk::Button::with_label(title);
        let primary = if quick { 2 } else { 3 };
        if index >= primary {
            secondary_actions.append(&b);
        } else {
            action_row.attach(&b, index as i32, 0, 1, 1);
        }
        action_buttons.push((action, b));
    }
    let file_actions_popup = gtk::Popover::new();
    file_actions_popup.set_child(Some(&secondary_actions));
    action_row.attach(
        &gtk::MenuButton::builder()
            .label(tr("Dateiaktionen", "File Actions"))
            .popover(&file_actions_popup)
            .build(),
        if quick { 2 } else { 3 },
        0,
        1,
        1,
    );
    body.append(&action_row);
    let utility_row = gtk::Grid::builder()
        .column_spacing(6)
        .row_spacing(6)
        .build();
    let mut utilities = Vec::new();
    for (index, (action, title)) in [
        ("templates", tr("Vorlagen …", "Templates…")),
        ("export", tr("Export …", "Export…")),
        ("duplicates", tr("Dubletten …", "Duplicates…")),
        (
            "archive-storage",
            tr("Temporärer Archivspeicher …", "Temporary Archive Storage…"),
        ),
        (
            "compare-folders",
            tr("Ordner vergleichen …", "Compare Folders…"),
        ),
        ("filter", tr("Ansichtsfilter …", "View Filter…")),
        ("reset-filter", tr("Filter zurücksetzen", "Reset Filter")),
        (
            "save-recording",
            tr("Aufzeichnung sichern …", "Save Recording…"),
        ),
        (
            "load-recording",
            tr("Aufzeichnung öffnen …", "Open Recording…"),
        ),
        ("update", tr("Updates …", "Updates…")),
        ("fastra", tr("In Fastra zeigen", "Show in Fastra")),
        (
            "regex-templates",
            tr("Regex-Vorlagen …", "Regex Templates…"),
        ),
    ]
    .into_iter()
    .enumerate()
    {
        let b = gtk::Button::with_label(title);
        let columns = if quick { 3 } else { 5 };
        utility_row.attach(&b, (index % columns) as i32, (index / columns) as i32, 1, 1);
        utilities.push((action, b));
    }
    let tools_popup = gtk::Popover::new();
    if quick {
        filters_body.append(&utility_row);
    } else {
        tools_popup.set_child(Some(&utility_row));
        action_row.attach(
            &gtk::MenuButton::builder()
                .label(tr("Werkzeuge", "Tools"))
                .popover(&tools_popup)
                .build(),
            4,
            0,
            1,
            1,
        );
    }
    let evidence = evidence::EvidencePane::new(&result_overlay, &body);
    body.insert_child_after(&evidence.split, Some(&states.banner));
    let status = label(tr("Return startet die Suche", "Press Return to search"));
    status.set_ellipsize(gtk::pango::EllipsizeMode::End);
    body.append(&status);
    window.set_child(Some(&body));
    let ui = Rc::new(Ui {
        window,
        model,
        quick,
        root_confirmed: std::cell::Cell::new(!needs_scope),
        query,
        roots,
        roots_button: choose.clone(),
        search_button,
        filters_expander: expander.clone(),
        active_filters,
        mode,
        only,
        checks,
        encoding,
        encodings,
        metadata_field: metadata_field.clone(),
        metadata_fields: metadata_fields.clone(),
        filters,
        date_values,
        date_labels,
        date_signature: RefCell::new(String::new()),
        terms,
        excludes,
        criteria: RefCell::new(None),
        criteria_enabled,
        results,
        evidence,
        status,
        states,
        inputs_dirty: std::cell::Cell::new(true),
        criteria_changed: std::cell::Cell::new(false),
        evidence_identity: RefCell::new(None),
        evidence_occurrence: std::cell::Cell::new(0),
        evidence_load: RefCell::new(None),
        evidence_at_end: std::cell::Cell::new(false),
        last_evidence_check: RefCell::new(std::time::Instant::now()),
        rebuilding: std::cell::Cell::new(false),
        run: RefCell::new(None),
        report: RefCell::new(None),
        report_text: RefCell::new(String::new()),
        actions: RefCell::new(Default::default()),
        preview_window: RefCell::new(None),
        all_hits: RefCell::new(Vec::new()),
        collapsed: RefCell::new(Default::default()),
        projection_dirty: std::cell::Cell::new(false),
        arrival_prefix: std::cell::Cell::new(false),
        last_projection: RefCell::new(std::time::Instant::now()),
        ended: std::cell::Cell::new(true),
        run_state: RefCell::new("idle".into()),
        warning_count: std::cell::Cell::new(0),
        control: RefCell::new(if quick {
            None
        } else {
            control::Server::start().ok()
        }),
        retained_options: RefCell::new(Vec::new()),
        root_identity: RefCell::new(None),
        preview_jobs: RefCell::new(Vec::new()),
        preview_lease: RefCell::new(None),
        preview_docked_id: RefCell::new(None),
        thumbnails: RefCell::new(Default::default()),
        preview_epoch: std::cell::Cell::new(0),
        preview_page: std::cell::Cell::new(0),
        drag_waiting: RefCell::new(Default::default()),
        drag_results: RefCell::new(Default::default()),
        suppress_quick: std::cell::Cell::new(false),
        quick_epoch: std::cell::Cell::new(0),
        quick_timer: RefCell::new(None),
        last_configuration: RefCell::new(None),
        previous_searches: RefCell::new(Vec::new()),
        saved_results: RefCell::new(Vec::new()),
        replaying_search: std::cell::Cell::new(false),
        initial_selection: RefCell::new(std::collections::HashSet::new()),
    });
    ui.sync_dates();
    ui.update_search_mode();
    search_state::connect(&ui);
    for factory in &ui.results.table_factories {
        ui.install_result_menu(factory);
    }
    ui.install_result_menu(&ui.results.grid_factory);
    ui.install_result_menu(&ui.results.two_line_factory);
    let weak = Rc::downgrade(&ui);
    ui.evidence.restart.connect_clicked(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.start();
        }
    });
    if !needs_scope {
        *ui.root_identity.borrow_mut() = Some((
            display_os_path(directory.as_os_str()).into_owned(),
            vec![directory.clone()],
        ));
    }
    let weak = Rc::downgrade(&ui);
    ui.results.grid_factory.connect_bind(move |_, item| {
        if let Some(ui) = weak.upgrade() {
            let item = item.downcast_ref::<gtk::ListItem>().unwrap();
            if let (Some(object), Some(container)) = (
                item.item().and_downcast::<glib::BoxedAnyObject>(),
                item.child().and_downcast::<gtk::Box>(),
            ) {
                if let Some(image) = container.first_child().and_downcast::<gtk::Image>() {
                    ui.queue_thumbnail(item, &image, &object.borrow::<Value>());
                }
            }
        }
    });
    let weak = Rc::downgrade(&ui);
    ui.query.connect_activate(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.start();
        }
    });
    let weak = Rc::downgrade(&ui);
    ui.mode.connect_selected_notify(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.update_search_mode();
            if ui.run.borrow().is_none() {
                ui.results.column_layout.apply(ui.result_layout_mode());
            }
        }
    });
    let weak = Rc::downgrade(&ui);
    ui.query.connect_changed(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.search_inputs_changed();
        }
    });
    for (key, check) in &ui.checks {
        let weak = Rc::downgrade(&ui);
        let affects_fuzzy = matches!(*key, "exact" | "regex");
        check.connect_toggled(move |_| {
            if let Some(ui) = weak.upgrade() {
                if affects_fuzzy {
                    ui.update_search_mode();
                }
                ui.search_inputs_changed();
            }
        });
    }
    for control in [&ui.mode, &ui.only, &ui.encoding] {
        let weak = Rc::downgrade(&ui);
        control.connect_selected_notify(move |_| {
            if let Some(ui) = weak.upgrade() {
                ui.search_inputs_changed();
            }
        });
    }
    for (_, entry) in &ui.filters {
        let weak = Rc::downgrade(&ui);
        entry.connect_changed(move |_| {
            if let Some(ui) = weak.upgrade() {
                ui.search_inputs_changed();
            }
        });
    }
    for editor in [&ui.roots, &ui.terms, &ui.excludes] {
        let weak = Rc::downgrade(&ui);
        editor.buffer().connect_changed(move |_| {
            if let Some(ui) = weak.upgrade() {
                ui.search_inputs_changed();
            }
        });
    }
    let weak = Rc::downgrade(&ui);
    ui.criteria_enabled.connect_toggled(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.search_inputs_changed();
        }
    });
    let weak = Rc::downgrade(&ui);
    ui.search_button.connect_clicked(move |_| {
        if let Some(ui) = weak.upgrade() {
            if ui.ended.get() {
                ui.start();
            } else {
                ui.cancel_quick_timer();
                let _ = ui.model.call(json!({"operation":"cancel"}));
            }
        }
    });
    let weak = Rc::downgrade(&ui);
    saved.connect_clicked(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.show_saved_results();
        }
    });
    let weak = Rc::downgrade(&ui);
    history.connect_clicked(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.show_history();
        }
    });
    let weak = Rc::downgrade(&ui);
    choose.connect_clicked(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.choose_root();
        }
    });
    let weak = Rc::downgrade(&ui);
    report.connect_clicked(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.show_report();
        }
    });
    let weak = Rc::downgrade(&ui);
    handoff.connect_clicked(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.handoff();
        }
    });
    for (action, button) in action_buttons {
        let weak = Rc::downgrade(&ui);
        let popup = file_actions_popup.downgrade();
        button.connect_clicked(move |_| {
            if let Some(popup) = popup.upgrade() {
                popup.popdown();
            }
            if let Some(ui) = weak.upgrade() {
                if action == "trash" {
                    ui.trash();
                } else {
                    ui.act(action);
                }
            }
        });
    }
    let weak = Rc::downgrade(&ui);
    ui.results
        .selection
        .connect_selection_changed(move |_, _, _| {
            if let Some(ui) = weak.upgrade() {
                if !ui.rebuilding.get() {
                    ui.preview_page.set(0);
                    ui.update_preview();
                    ui.update_docked_preview();
                }
            }
        });
    let weak = Rc::downgrade(&ui);
    ui.evidence.notebook.connect_page_notify(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.update_docked_preview();
        }
    });
    let weak = Rc::downgrade(&ui);
    ui.evidence.enabled.connect_toggled(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.evidence.show_controls(ui.evidence.enabled.is_active());
            if ui.evidence.enabled.is_active() {
                ui.evidence
                    .notebook
                    .set_current_page(Some(if ui.search_mode() == "name" { 2 } else { 1 }));
            } else {
                ui.dismiss_docked_preview();
            }
            ui.update_preview();
        }
    });
    let weak = Rc::downgrade(&ui);
    ui.results.table.connect_activate(move |_, position| {
        if let Some(ui) = weak.upgrade() {
            ui.activate_row(position);
        }
    });
    let weak = Rc::downgrade(&ui);
    edit_criteria.connect_clicked(move |_| {
        if let Some(ui) = weak.upgrade() {
            criteria::open(&ui);
        }
    });
    let key = gtk::EventControllerKey::new();
    key.set_propagation_phase(gtk::PropagationPhase::Capture);
    let weak = Rc::downgrade(&ui);
    key.connect_key_pressed(move |_, key, _, modifiers| {
        let Some(ui) = weak.upgrade() else {
            return glib::Propagation::Proceed;
        };
        if modifiers == gdk::ModifierType::CONTROL_MASK && key == gdk::Key::c {
            ui.act("copy");
            return glib::Propagation::Stop;
        }
        if modifiers.is_empty() && key == gdk::Key::Escape {
            if let Some(p) = ui.preview_window.borrow_mut().take() {
                p.close();
            } else if ui.quick {
                ui.window.close();
            }
            return glib::Propagation::Stop;
        }
        if modifiers.is_empty() && key == gdk::Key::space && !ui.query.has_focus() {
            ui.act("preview");
            return glib::Propagation::Stop;
        }
        glib::Propagation::Proceed
    });
    ui.results.stack.add_controller(key);
    let weak = Rc::downgrade(&ui);
    ui.window.connect_close_request(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.cancel_quick_timer();
            ui.results.column_layout.save();
            let _ = ui.model.call(json!({"operation":"cleanup"}));
            favenio_core::process::shutdown_searches();
        }
        glib::Propagation::Proceed
    });
    if let Some(config) = configuration {
        let input = config.get("configuration").unwrap_or(&config);
        ui.apply_configuration(input);
        ui.start();
        *ui.initial_selection.borrow_mut() = strings(&config["selection"]).into_iter().collect();
    }
    results::connect_controls(&ui);
    for (action, button) in utilities {
        let weak = Rc::downgrade(&ui);
        let popup = tools_popup.downgrade();
        button.connect_clicked(move |_| {
            if let Some(popup) = popup.upgrade() {
                popup.popdown();
            }
            if let Some(ui) = weak.upgrade() {
                ui.utility(action);
            }
        });
    }
    let weak = Rc::downgrade(&ui);
    metadata_field.connect_selected_notify(move |f| {
        if let Some(ui) = weak.upgrade() {
            ui.retained_options
                .borrow_mut()
                .retain(|v| v["name"] != "field");
            if let Some(field) = f
                .selected()
                .checked_sub(1)
                .and_then(|index| metadata_fields.get(index as usize))
            {
                ui.retained_options
                    .borrow_mut()
                    .push(json!({"name":"field","value":field}));
            }
            ui.search_inputs_changed();
        }
    });
    let global_key = gtk::EventControllerKey::new();
    global_key.set_propagation_phase(gtk::PropagationPhase::Capture);
    let weak = Rc::downgrade(&ui);
    global_key.connect_key_pressed(move |_, key, _, modifiers| {
        let Some(ui) = weak.upgrade() else {
            return glib::Propagation::Proceed;
        };
        if key == gdk::Key::Escape && modifiers.is_empty() {
            if let Some(window) = ui.preview_window.borrow_mut().take() {
                ui.preview_epoch.set(ui.preview_epoch.get() + 1);
                window.close();
                return glib::Propagation::Stop;
            }
            if ui.quick {
                ui.window.close();
                return glib::Propagation::Stop;
            }
        }
        if ui.quick
            && modifiers == gdk::ModifierType::CONTROL_MASK
            && (key == gdk::Key::Return || key == gdk::Key::KP_Enter)
        {
            ui.handoff();
            return glib::Propagation::Stop;
        }
        if modifiers == gdk::ModifierType::CONTROL_MASK && key == gdk::Key::f {
            ui.query.grab_focus();
            return glib::Propagation::Stop;
        }
        glib::Propagation::Proceed
    });
    ui.window.add_controller(global_key);
    for widget in [
        ui.results.table.clone().upcast::<gtk::Widget>(),
        ui.results.grid.clone().upcast::<gtk::Widget>(),
        ui.results.two_line.clone().upcast::<gtk::Widget>(),
    ] {
        let source = gtk::DragSource::new();
        source.set_actions(gdk::DragAction::COPY);
        let weak = Rc::downgrade(&ui);
        source.connect_prepare(move |_, _, _| {
            let ui = weak.upgrade()?;
            drag::Provider::new(&ui).map(|provider| provider.upcast())
        });
        widget.add_controller(source);
    }
    evidence::connect_navigation(&ui);
    ui.refresh_active_filters();
    ui.refresh_scope_caption();
    ui.refresh_search_state();
    ui.window.present();
    if needs_scope {
        ui.status.set_text(tr(
            "Zuerst einen Suchbereich wählen.",
            "Choose a search scope first.",
        ));
        ui.choose_root();
    }
    ui.query.grab_focus();
    glib::timeout_add_local_once(Duration::from_secs(15), || {
        if let Ok(folder) = executable_folder() {
            let mut command = std::process::Command::new(folder.join("helpers/favenio-update"));
            command.args(["--check", "--notify"]);
            apply_language_env(&mut command);
            let _ = command.spawn();
        }
    });
    let polled = ui.clone();
    glib::timeout_add_local(Duration::from_millis(40), move || {
        if !polled.window.is_visible() {
            return glib::ControlFlow::Break;
        }
        polled.poll();
        polled.poll_control();
        glib::ControlFlow::Continue
    });
    ui
}
fn executable_folder() -> Result<PathBuf, String> {
    let executable = std::env::current_exe().map_err(|error| error.to_string())?;
    executable
        .parent()
        .map(std::path::Path::to_path_buf)
        .ok_or_else(|| tr("Programmordner fehlt.", "Application folder is missing.").to_string())
}

fn installation_lease(executable: &std::path::Path) -> Result<Option<std::fs::File>, String> {
    use std::os::fd::AsRawFd;
    use std::os::unix::fs::OpenOptionsExt;
    let Some(versions) = executable.parent().and_then(|folder| folder.parent()) else {
        return Ok(None);
    };
    if versions.file_name().and_then(|name| name.to_str()) != Some("versions") {
        return Ok(None);
    }
    let root = versions.parent().ok_or(tr(
        "Installationsordner fehlt",
        "Installation folder is missing",
    ))?;
    let open_lock = |name| {
        std::fs::OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .mode(0o600)
            .custom_flags(libc::O_NOFOLLOW)
            .open(root.join(name))
            .map_err(|error| error.to_string())
    };
    let file = open_lock("lifecycle.lock")?;
    let try_lifecycle = || unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_SH | libc::LOCK_NB) };
    if try_lifecycle() != 0 {
        let error = std::io::Error::last_os_error();
        if error.kind() != std::io::ErrorKind::WouldBlock {
            return Err(error.to_string());
        }
        let prune = open_lock("prune.lock")?;
        // Die Bereinigung hält diese Sperre vor und während ihrer exklusiven
        // Installationssperre. Bei einer Deinstallation ist prune.lock frei.
        loop {
            if unsafe { libc::flock(prune.as_raw_fd(), libc::LOCK_SH) } == 0 {
                break;
            }
            let error = std::io::Error::last_os_error();
            if error.kind() != std::io::ErrorKind::Interrupted {
                return Err(error.to_string());
            }
        }
        if try_lifecycle() != 0 {
            return Err(tr(
                "Die Favenio-Installation wird gerade entfernt. Danach erneut starten.",
                "The Favenio installation is currently being removed. Launch again afterward.",
            )
            .into());
        }
        if !executable.is_file() {
            return Err(tr(
                "Diese Favenio-Version wurde entfernt. Favenio erneut starten.",
                "This Favenio version was removed. Launch Favenio again.",
            )
            .into());
        }
    }
    Ok(Some(file))
}
fn main() {
    let installation = match std::env::current_exe()
        .map_err(|error| error.to_string())
        .and_then(|path| installation_lease(&path))
    {
        Ok(lease) => lease,
        Err(error) => {
            eprintln!("favenio: {error}");
            std::process::exit(2);
        }
    };

    let native_arguments: Vec<_> = std::env::args_os().collect();
    let arguments: Vec<String> = native_arguments
        .iter()
        .map(|s| s.to_string_lossy().into_owned())
        .collect();
    let quick = arguments.iter().any(|s| s == "--quick")
        || arguments
            .first()
            .is_some_and(|s| s.ends_with("favenio-quick"));
    let directory = native_arguments
        .windows(2)
        .find(|p| p[0] == "--directory")
        .map(|p| PathBuf::from(&p[1]))
        .unwrap_or_else(|| std::env::current_dir().unwrap_or_else(|_| PathBuf::from("/")));
    if native_arguments
        .get(1)
        .is_some_and(|s| s == "--render-image" || s == "--normalize-ocr")
    {
        if let Err(e) = decoder::run(&native_arguments) {
            eprintln!("{e}");
            std::process::exit(2)
        }
        return;
    }
    let mut config = arguments
        .windows(2)
        .find(|p| p[0] == "--configuration")
        .and_then(|p| serde_json::from_str::<Value>(&p[1]).ok());
    if let Some(pair) = native_arguments
        .windows(2)
        .find(|p| p[0] == "--configuration-file")
    {
        match handoff::read(&PathBuf::from(&pair[1])) {
            Ok(value) => config = Some(value),
            Err(error) => {
                eprintln!("favenio: {error}");
                std::process::exit(2)
            }
        }
    }
    let folder = match executable_folder() {
        Ok(folder) => folder,
        Err(error) => {
            eprintln!("favenio: {error}");
            std::process::exit(2)
        }
    };
    let engine = folder.join("favenio.py");
    std::env::set_var("FAVENIO_ENGINE", engine);
    if arguments.iter().any(|s| s == "--control-capabilities") {
        match Model::load(&folder).and_then(|m| m.call(json!({"operation":"capabilities"}))) {
            Ok(value) => println!("{}", value["capabilities"]),
            Err(e) => {
                eprintln!("{e}");
                std::process::exit(2)
            }
        }
        return;
    }
    if arguments.iter().any(|s| s == "--self-test") {
        match Model::load(&folder).and_then(|m| m.call(json!({"operation":"catalog"}))) {
            Ok(_) => {
                println!("FAVENIO RUNTIME OK");
                return;
            }
            Err(e) => {
                eprintln!("{e}");
                std::process::exit(2)
            }
        }
    }
    let needs_scope = quick
        && config.is_none()
        && !native_arguments
            .windows(2)
            .any(|pair| pair[0] == "--directory");
    typography::register_fonts(&folder.join("fonts"));
    let rendered = Rc::new(std::cell::Cell::new(false));
    let rendered_on_activate = rendered.clone();
    let runtime_folder = folder.clone();
    let app = gtk::Application::builder()
        .application_id(if quick {
            "org.favenio.Quick"
        } else {
            "org.favenio.Main"
        })
        .flags(gio::ApplicationFlags::NON_UNIQUE)
        .build();
    app.connect_startup(|_| typography::apply());
    app.connect_activate(move |app| match Model::load(&runtime_folder) {
        Ok(model) => {
            let ui = build(
                app,
                model,
                quick,
                directory.clone(),
                config.clone(),
                needs_scope,
            );
            let rendered = rendered_on_activate.clone();
            ui.window.add_tick_callback(move |_, clock| {
                // Erst nach dem Zeichnen darf diese Version alte Pakete freigeben.
                let rendered = rendered.clone();
                let handler = Rc::new(std::cell::Cell::new(None));
                let once = handler.clone();
                handler.set(Some(clock.connect_after_paint(move |clock| {
                    rendered.set(true);
                    if let Some(id) = once.take() {
                        clock.disconnect(id);
                    }
                })));
                glib::ControlFlow::Break
            });
        }
        Err(error) => {
            eprintln!("favenio: {error}");
            app.quit();
        }
    });
    let exit = app.run_with_args::<&str>(&[]);
    let installed = installation.is_some();
    drop(installation);
    if exit == glib::ExitCode::SUCCESS && installed && rendered.get() {
        let _ = std::process::Command::new("/usr/bin/python3")
            .arg("-B")
            .arg(folder.join("update/coordinator.py"))
            .arg("--prune-after-run")
            .stdin(std::process::Stdio::null())
            .status();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::ffi::OsStrExt;

    fn pump_until(duration: Duration, mut stop: impl FnMut() -> bool) {
        let context = glib::MainContext::default();
        let deadline = std::time::Instant::now() + duration;
        while std::time::Instant::now() < deadline {
            while context.iteration(false) {}
            if stop() {
                return;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        while context.iteration(false) {}
    }

    #[test]
    fn installed_start_waits_for_pruning_but_reports_uninstall() {
        use std::os::fd::AsRawFd;
        use std::sync::mpsc;

        let root =
            std::env::temp_dir().join(format!("favenio-lease-test-{}", glib::uuid_string_random()));
        let bin = root.join("versions/1.0.0/favenio");
        std::fs::create_dir_all(bin.parent().unwrap()).unwrap();
        std::fs::write(&bin, "").unwrap();
        let lease = std::fs::File::create(root.join("lifecycle.lock")).unwrap();
        let prune = std::fs::File::create(root.join("prune.lock")).unwrap();
        assert_eq!(unsafe { libc::flock(lease.as_raw_fd(), libc::LOCK_EX) }, 0);
        assert!(installation_lease(&bin).is_err());
        assert_eq!(unsafe { libc::flock(prune.as_raw_fd(), libc::LOCK_EX) }, 0);

        let (send, receive) = mpsc::channel();
        let restart = std::thread::spawn(move || {
            send.send(installation_lease(&bin).map(|lease| lease.is_some()))
                .unwrap();
        });
        assert!(matches!(
            receive.recv_timeout(Duration::from_millis(150)),
            Err(mpsc::RecvTimeoutError::Timeout)
        ));
        drop(lease);
        drop(prune);
        assert_eq!(
            receive.recv_timeout(Duration::from_secs(5)).unwrap(),
            Ok(true)
        );
        restart.join().unwrap();
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn quick_recording_and_scope_apply_preserve_session() {
        let repo = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .parent()
            .unwrap()
            .to_path_buf();
        let engine_dir = std::env::var_os("FAVENIO_ENGINE")
            .map(PathBuf::from)
            .and_then(|path| path.parent().map(PathBuf::from))
            .unwrap_or(repo);
        let fixture = std::env::temp_dir().join(format!(
            "favenio-linux-ui-test-{}",
            glib::uuid_string_random()
        ));
        std::fs::create_dir_all(&fixture).unwrap();
        std::fs::write(fixture.join("needle.txt"), "needle\n").unwrap();

        let fonts = engine_dir.join("fonts");
        let check_fonts = fonts.is_dir();
        typography::register_fonts(&fonts);
        let app = gtk::Application::builder()
            .application_id("org.favenio.QuickTest")
            .flags(gio::ApplicationFlags::NON_UNIQUE)
            .build();
        let fixture_dir = fixture.clone();
        let ran = Rc::new(std::cell::Cell::new(false));
        let ran_flag = ran.clone();
        app.connect_startup(|_| typography::apply());
        app.connect_activate(move |app| {
            let model = Model::load(&engine_dir).expect("model load");
            let ui = build(app, model, true, fixture_dir.clone(), None, false);
            if check_fonts {
                const SAMPLE: &str = "Favenio 012345";
                for (layout, family) in [
                    (ui.query.create_pango_layout(Some(SAMPLE)), "Geist"),
                    (ui.roots.create_pango_layout(Some(SAMPLE)), "Geist Mono"),
                ] {
                    let runs = layout.line(0).expect("text layout").runs();
                    assert!(!runs.is_empty());
                    for run in runs {
                        let font = run.item().analysis().font();
                        assert_eq!(font.describe().family().as_deref(), Some(family));
                    }
                }
            }

            let sorter = ui.results.table.sorter().and_downcast::<gtk::ColumnViewSorter>().unwrap();
            ui.results.sorting.set_selected(SORT_KEYS.iter().position(|key| *key == "size").unwrap() as u32);
            assert_eq!(sorter.primary_sort_column().and_then(|column| column.id()).as_deref(), Some("size"));
            ui.results.ascending.set_active(false);
            assert_eq!(sorter.primary_sort_order(), gtk::SortType::Descending);
            ui.results.sorting.set_selected(SORT_KEYS.iter().position(|key| *key == "arrival").unwrap() as u32);
            assert!(sorter.primary_sort_column().is_none());

            // 1. Gültige Suche ausführen und aufzeichnen.
            ui.query.set_text("needle");
            ui.start();
            pump_until(Duration::from_secs(10), || {
                ui.poll();
                ui.ended.get() && !ui.all_hits.borrow().is_empty()
            });
            assert_eq!(ui.all_hits.borrow().len(), 1);
            let captured = ui
                .model
                .call(json!({"operation":"captureRecording","indices":[]}))
                .expect("capture recording");

            // 2. Ungültige Breite und geänderten Kalender setzen, dann Aufzeichnung öffnen.
            if let Some((_, minw)) = ui.filters.iter().find(|(key, _)| *key == "minw") {
                minw.set_text("ungueltig");
            }
            if let Some(modified) = ui.date_values.get("modified") {
                *modified.borrow_mut() = Some(json!({
                    "kind": "relative",
                    "preset": "today",
                    "timeZone": "UTC"
                }));
            }
            ui.poll();
            let opened = ui
                .model
                .call(json!({"operation":"openRecording","data":captured["data"]}))
                .expect("open recording");
            ui.install_recording(opened);
            assert!(ui
                .status
                .text()
                .contains(tr("· abgeschlossen ·", "· completed ·")));
            let recorded_run = ui.run.borrow().clone().expect("recorded run id");

            // Über die 600-ms-Entprellung hinaus darf keine Live-Suche starten.
            pump_until(Duration::from_millis(900), || false);
            assert_eq!(ui.run.borrow().as_deref(), Some(recorded_run.as_str()));
            assert_eq!(*ui.run_state.borrow(), "recorded");

            // Ein manueller Neustart erhält die Suchanfrage und verwirft
            // beide Filter der alten Trefferliste, auch nach einer Aufzeichnung.
            ui.results.path_filter.set_text("ausgeblendeter-pfad");
            ui.set_context_filter(Some(results::ContextFilter::Extension("pdf".into())));
            assert_eq!(ui.results.store.n_items(), 0);
            ui.start();
            let restarted_run = ui.run.borrow().clone().expect("restarted run id");
            assert_ne!(restarted_run, recorded_run);
            pump_until(Duration::from_secs(10), || {
                ui.poll();
                ui.ended.get() && !ui.all_hits.borrow().is_empty()
            });
            assert_eq!(*ui.run_state.borrow(), "completed");
            assert!(ui.results.path_filter.text().is_empty());
            assert!(ui.results.context_filter.borrow().is_none());
            assert_eq!(ui.results.store.n_items(), 1);

            // 3. Bereichsübernahme mit leerem Muster, positivem Filter und zwei
            // Byte-Wurzeln gleichen Verlust-Präfixes darf die bisherige Sitzung nicht leeren.
            let suppressed = ui.suppress_quick.replace(true);
            ui.query.set_text("");
            if let Some((_, min_size)) = ui.filters.iter().find(|(key, _)| *key == "min-size") {
                min_size.set_text("1");
            }
            ui.suppress_quick.set(suppressed);
            let mut first_bytes = fixture_dir.as_os_str().as_bytes().to_vec();
            first_bytes.extend_from_slice(b"/root-\xff");
            let mut second_bytes = fixture_dir.as_os_str().as_bytes().to_vec();
            second_bytes.extend_from_slice(b"/root-\xfe");
            let first_path = PathBuf::from(std::ffi::OsString::from_vec(first_bytes));
            let second_path = PathBuf::from(std::ffi::OsString::from_vec(second_bytes));
            let display = format!(
                "{}\n{}",
                display_os_path(first_path.as_os_str()),
                display_os_path(second_path.as_os_str())
            );
            ui.apply_scope_paths(display, vec![first_path, second_path]);
            assert_eq!(ui.run.borrow().as_deref(), Some(restarted_run.as_str()));
            assert_eq!(ui.all_hits.borrow().len(), 1);
            assert!(ui.model.call(json!({"operation":"handoff"})).is_ok());

            ran_flag.set(true);
            ui.window.close();
            app.quit();
        });
        let _ = app.run_with_args::<&str>(&[]);
        let _ = std::fs::remove_dir_all(&fixture);
        assert!(ran.get(), "GTK test callback did not execute");
    }
}
