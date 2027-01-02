use super::*;

impl Ui {
    pub(super) fn utility(self: &Rc<Self>, action: &str) {
        match action {
            "fastra" => {
                let selected = self.selected();
                if selected.len() != 1 {
                    self.status.set_text(tr(
                        "Für Fastra genau einen Treffer auswählen.",
                        "Select exactly one hit for Fastra.",
                    ));
                    return;
                }
                match self
                    .model
                    .call(json!({"operation":"fastra","index":selected[0]["index"]}))
                {
                    Ok(_) => {}
                    Err(e) => self.status.set_text(&e),
                }
            }
            "templates" => self.templates(),
            "regex-templates" => self.regex_templates(),
            "export" => self.export_dialog(),
            "compare-folders" => self.compare_folders(),
            "archive-storage" => self.show_archive_storage(),
            "duplicates" => {
                if !self.ended.get() {
                    self.status.set_text(tr(
                        "Suche vor der Dublettenprüfung beenden oder abbrechen.",
                        "Finish or cancel the search before checking for duplicates.",
                    ));
                    return;
                }
                let selected = self.selected_rows();
                let indices = if selected.is_empty() {
                    self.visible_hit_indices()
                } else {
                    selected
                        .iter()
                        .filter_map(|hit| hit.borrow::<Value>()["index"].as_u64())
                        .collect()
                };
                match self
                    .model
                    .call(json!({"operation":"duplicates","indices":indices}))
                {
                    Ok(_) => self
                        .status
                        .set_text(tr("Dublettenprüfung läuft …", "Checking for duplicates…")),
                    Err(e) => self.status.set_text(&e),
                }
            }
            "filter" => {
                if !self.ended.get() {
                    self.status.set_text(tr(
                        "Suche vor dem Ansichtsfilter beenden oder abbrechen.",
                        "Finish or cancel the search before applying a view filter.",
                    ));
                    return;
                }
                criteria::open_filter(self);
            }
            "reset-filter" => {
                let _ = self.model.call(json!({"operation":"resetFilter"}));
                self.results.path_filter.set_text("");
                self.set_context_filter(None);
            }
            "save-recording" => self.save_recording(),
            "load-recording" => self.load_recording(),
            "update" => self.update_dialog(),
            _ => {}
        }
    }
    fn visible_hit_indices(&self) -> Vec<u64> {
        let response = self.model.projection(
            self.result_order(&self.run.borrow()),
            "none",
            Vec::new(),
            false,
        );
        let Ok(response) = response else {
            return Vec::new();
        };
        let hits = self.all_hits.borrow();
        let path = self.path_filter_text();
        let context = self.results.context_filter.borrow();
        response
            .rows
            .into_iter()
            .filter_map(|row| match row {
                model_search::ProjectionRow::Hit { index } => {
                    let hit = hits.get(index)?.borrow::<Value>();
                    results::path_matches(&hit, &path, &context)
                        .then(|| hit["index"].as_u64())
                        .flatten()
                }
                model_search::ProjectionRow::Group { .. } => None,
            })
            .collect()
    }
    fn regex_templates(self: &Rc<Self>) {
        let catalog = match self.model.call(json!({"operation":"catalog"})) {
            Ok(value) => value,
            Err(error) => {
                self.status.set_text(&error);
                return;
            }
        };
        let window = gtk::Window::builder()
            .title(tr("Regex-Vorlagen", "Regex Templates"))
            .transient_for(&self.window)
            .default_width(600)
            .default_height(500)
            .build();
        let list = gtk::ListBox::new();
        for value in catalog["regexTemplates"].as_array().into_iter().flatten() {
            let button = gtk::Button::with_label(&format!(
                "{} · {}",
                value["category"].as_str().unwrap_or(""),
                value["name"].as_str().unwrap_or("")
            ));
            button.set_tooltip_text(Some(&if is_german() {
                format!(
                    "{}\nBeispiel: {}",
                    value["regex"].as_str().unwrap_or(""),
                    value["example"].as_str().unwrap_or("")
                )
            } else {
                format!(
                    "{}\nExample: {}",
                    value["regex"].as_str().unwrap_or(""),
                    value["example"].as_str().unwrap_or("")
                )
            }));
            let regex = value["regex"].as_str().unwrap_or("").to_owned();
            let weak = Rc::downgrade(self);
            let dialog = window.clone();
            button.connect_clicked(move |_| {
                if let Some(ui) = weak.upgrade() {
                    ui.query.set_text(&regex);
                    if let Some((_, check)) = ui.checks.iter().find(|(name, _)| *name == "regex") {
                        check.set_active(true);
                    }
                    dialog.close();
                    ui.query.grab_focus();
                }
            });
            list.append(&button);
        }
        window.set_child(Some(&gtk::ScrolledWindow::builder().child(&list).build()));
        window.present();
    }
    fn templates(self: &Rc<Self>) {
        let window = gtk::Window::builder()
            .title(tr("Suchvorlagen", "Search Templates"))
            .transient_for(&self.window)
            .default_width(600)
            .default_height(420)
            .build();
        let body = column();
        body.set_margin_top(12);
        body.set_margin_bottom(12);
        body.set_margin_start(12);
        body.set_margin_end(12);
        let list = gtk::ListBox::new();
        list.set_selection_mode(gtk::SelectionMode::Single);
        let initial = self
            .model
            .call(json!({"operation":"templates"}))
            .unwrap_or(Value::Null);
        let templates = initial["templates"].as_array().cloned().unwrap_or_default();
        for template in &templates {
            list.append(&label(template["name"].as_str().unwrap_or("")));
        }
        body.append(
            &gtk::ScrolledWindow::builder()
                .child(&list)
                .vexpand(true)
                .build(),
        );
        let name = gtk::Entry::builder()
            .placeholder_text(tr("Name der neuen Vorlage", "New template name"))
            .build();
        body.append(&name);
        let dynamic = gtk::CheckButton::with_label(tr(
            "Aktuell gewählte Suchbereiche beim Laden verwenden",
            "Use the Current Scopes When Loading",
        ));
        body.append(&dynamic);
        let actions = row();
        let load = gtk::Button::with_label(tr("Laden", "Load"));
        let save = gtk::Button::with_label(tr("Aktuelle Suche sichern", "Save Current Search"));
        let delete = gtk::Button::with_label(tr("Löschen", "Delete"));
        let rename = gtk::Button::with_label(tr("Umbenennen", "Rename"));
        actions.append(&load);
        actions.append(&save);
        actions.append(&delete);
        actions.append(&rename);
        body.append(&actions);
        let issue = label("");
        issue.set_wrap(true);
        body.append(&issue);
        let weak = Rc::downgrade(self);
        let l = list.clone();
        let t = templates.clone();
        let w = window.clone();
        let feedback = issue.clone();
        load.connect_clicked(move |_| {
            if let (Some(ui), Some(row)) = (weak.upgrade(), l.selected_row()) {
                if let Some(template) = t.get(row.index() as usize) {
                    if template["useFinderFolder"] == true {
                        feedback.set_text(tr(
                            "Diese Vorlage braucht den aktuellen macOS-Finder-Ordner.",
                            "This template requires the current macOS Finder folder.",
                        ));
                    } else {
                        ui.apply_configuration(template);
                        w.close();
                    }
                }
            }
        });
        let weak = Rc::downgrade(self);
        let i = issue.clone();
        let w = window.clone();
        let save_name = name.clone();
        save.connect_clicked(move |_| {
            let name = &save_name;
            if name.text().trim().is_empty() {
                i.set_text(tr(
                    "Eine Vorlage braucht einen Namen.",
                    "A template requires a name.",
                ));
                return;
            }
            if let Some(ui) = weak.upgrade() {
                let mut request = json!(ui.configuration());
                request["operation"] = json!("templates");
                if dynamic.is_active() {
                    request["roots"] = json!([]);
                    request.as_object_mut().unwrap().remove("rootBytes");
                }
                request["name"] = json!(name.text().to_string());
                match ui.model.call(request) {
                    Ok(_) => w.close(),
                    Err(e) => i.set_text(&e),
                }
            }
        });
        let weak = Rc::downgrade(self);
        let l = list.clone();
        let t = templates.clone();
        let i = issue.clone();
        let field = name.clone();
        let w = window.clone();
        rename.connect_clicked(move |_| {
            if let (Some(ui), Some(row)) = (weak.upgrade(), l.selected_row()) {
                if let Some(template) = t.get(row.index() as usize) {
                    match ui.model.call(json!({"operation":"templates", "rename":template["name"], "newName":field.text().to_string()})) {
                        Ok(_) => w.close(), Err(error) => i.set_text(&error),
                    }
                }
            }
        });
        let weak = Rc::downgrade(self);
        let i = issue;
        let w = window.clone();
        delete.connect_clicked(move |_| {
            if let (Some(ui), Some(row)) = (weak.upgrade(), list.selected_row()) {
                if let Some(template) = templates.get(row.index() as usize) {
                    match ui
                        .model
                        .call(json!({"operation":"templates","delete":template["name"]}))
                    {
                        Ok(_) => w.close(),
                        Err(e) => i.set_text(&e),
                    }
                }
            }
        });
        window.set_child(Some(&body));
        window.present();
    }
    fn export_dialog(self: &Rc<Self>) {
        self.show_export_dialog(&self.window, None);
    }

    pub(super) fn show_export_dialog(
        self: &Rc<Self>,
        parent: &impl IsA<gtk::Window>,
        saved_hits: Option<Vec<Value>>,
    ) {
        let parent = parent.upcast_ref::<gtk::Window>();
        let window = gtk::Window::builder()
            .title(tr("Treffer exportieren", "Export Results"))
            .transient_for(parent)
            .modal(parent.is_modal())
            .default_width(450)
            .build();
        let body = column();
        let format = gtk::DropDown::from_strings(&[
            tr("Pfade (Text)", "Paths (Text)"),
            tr("Pfade (NUL-getrennt)", "Paths (NUL-separated)"),
            "JSON Lines",
            "CSV",
        ]);
        let selected = gtk::CheckButton::with_label(tr("Nur Auswahl", "Selection Only"));
        selected.set_active(!self.selected().is_empty());
        selected.set_visible(saved_hits.is_none());
        let save = gtk::Button::with_label(tr("Sichern …", "Save…"));
        let issue = label("");
        issue.set_wrap(true);
        body.append(&format);
        body.append(&selected);
        body.append(&save);
        body.append(&issue);
        let weak = Rc::downgrade(self);
        let w = window.downgrade();
        let parent = parent.downgrade();
        save.connect_clicked(move |_| {
            let (Some(ui), Some(w), Some(parent)) = (weak.upgrade(), w.upgrade(), parent.upgrade())
            else {
                return;
            };
            let formats = [
                ("paths", tr("favenio-treffer.txt", "favenio-results.txt")),
                (
                    "pathsNUL",
                    tr("favenio-treffer-nul.txt", "favenio-results-nul.txt"),
                ),
                (
                    "jsonl",
                    tr("favenio-treffer.jsonl", "favenio-results.jsonl"),
                ),
                ("csv", tr("favenio-treffer.csv", "favenio-results.csv")),
            ];
            let Some(&(format, name)) = formats.get(format.selected() as usize) else {
                issue.set_text(tr(
                    "Ein Exportformat auswählen.",
                    "Select an export format.",
                ));
                return;
            };
            let exported = if let Some(hits) = &saved_hits {
                let rows: Vec<_> = hits.iter().filter_map(|hit| hit["raw"].as_str()).collect();
                ui.model
                    .call(json!({"operation":"export","format":format,"hits":rows}))
                    .map(|value| value["data"].as_str().unwrap_or("").to_owned())
            } else {
                let indices = if selected.is_active() {
                    Some(
                        ui.selected()
                            .iter()
                            .filter_map(|hit| hit["index"].as_u64())
                            .collect(),
                    )
                } else if ui.has_path_filter() {
                    Some(ui.visible_hit_indices())
                } else {
                    None
                };
                ui.model
                    .export_current(ui.result_order(&ui.run.borrow()), format, indices)
            };
            match exported.and_then(|value| {
                base64::engine::general_purpose::STANDARD
                    .decode(value)
                    .map_err(|error| error.to_string())
            }) {
                Ok(data) => {
                    ui.save_bytes(
                        &parent,
                        tr("Treffer exportieren", "Export Results"),
                        name,
                        data,
                    );
                    w.close();
                }
                Err(error) => issue.set_text(&error),
            }
        });
        window.set_child(Some(&body));
        window.present();
    }
    fn save_bytes(
        self: &Rc<Self>,
        parent: &impl IsA<gtk::Window>,
        title: &str,
        name: &str,
        data: Vec<u8>,
    ) {
        let weak = Rc::downgrade(self);
        gtk::FileDialog::builder()
            .title(title)
            .initial_name(name)
            .build()
            .save(Some(parent), None::<&gio::Cancellable>, move |result| {
                if let (Some(ui), Ok(file)) = (weak.upgrade(), result) {
                    let status = ui.status.clone();
                    file.replace_contents_async(
                        data,
                        None,
                        false,
                        gio::FileCreateFlags::PRIVATE,
                        None::<&gio::Cancellable>,
                        move |result| match result {
                            Ok(_) => status.set_text(tr("Datei gesichert.", "File saved.")),
                            Err((_, e)) => status.set_text(&e.to_string()),
                        },
                    );
                }
            });
    }
    fn save_recording(self: &Rc<Self>) {
        match self.model.call(json!({"operation":"captureRecording","indices":self.selected().iter().filter_map(|v|v["index"].as_u64()).collect::<Vec<_>>()})) {
            Ok(value) => {
                if let Some(data) = value["data"]
                    .as_str()
                    .and_then(|s| base64::engine::general_purpose::STANDARD.decode(s).ok())
                {
                    self.save_bytes(
                        &self.window,
                        tr("Suchstand aufzeichnen", "Save Search Recording"),
                        tr("suche.favenio.json", "search.favenio.json"),
                        data,
                    );
                }
            }
            Err(e) => self.status.set_text(&e),
        }
    }
    fn load_recording(self: &Rc<Self>) {
        let weak = Rc::downgrade(self);
        gtk::FileDialog::builder()
            .title(tr("Aufzeichnung öffnen", "Open Recording"))
            .build()
            .open(Some(&self.window), None::<&gio::Cancellable>, move |result| {
                if let (Some(ui), Ok(file)) = (weak.upgrade(), result) {
                    let Some(path) = file.path() else { return };
                    use std::io::Read;
                    let data = std::fs::File::open(path).and_then(|f| {
                        let mut data = Vec::new();
                        f.take(196609).read_to_end(&mut data)?;
                        Ok(data)
                    });
                    match data {
                        Ok(data) if data.len() <= 196608 => match ui.model.call(
                            json!({"operation":"openRecording","data":base64::engine::general_purpose::STANDARD.encode(data)}),
                        ) {
                            Ok(value) => {
                                ui.install_recording(value);
                            }
                            Err(e) => ui.status.set_text(&e),
                        },
                        Ok(_) => ui.status.set_text(tr(
                            "Aufzeichnung überschreitet 192 KiB.",
                            "Recording exceeds 192 KiB.",
                        )),
                        Err(e) => ui.status.set_text(&e.to_string()),
                    }
                }
            });
    }
    fn update_dialog(self: &Rc<Self>) {
        // Der getrennte Koordinator verifiziert Pakete und ändert erst nach Zustimmung den Versionsverweis.
        let program = std::env::current_exe()
            .unwrap()
            .parent()
            .unwrap()
            .join("helpers/favenio-update");
        let mut command = std::process::Command::new(program);
        command.arg("--gui");
        apply_language_env(&mut command);
        match command.spawn() {
            Ok(_) => self
                .status
                .set_text(tr("Updateprüfung geöffnet.", "Update check opened.")),
            Err(e) => self.status.set_text(&if is_german() {
                format!("Updateprüfung konnte nicht starten: {e}")
            } else {
                format!("Update check could not be started: {e}")
            }),
        }
    }
}
