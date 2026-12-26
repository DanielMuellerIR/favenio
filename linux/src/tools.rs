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
                self.refresh_projection();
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
        response
            .rows
            .into_iter()
            .filter_map(|row| match row {
                model_search::ProjectionRow::Hit { index } => {
                    hits.get(index)?.borrow::<Value>()["index"].as_u64()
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
        load.connect_clicked(move |_| {
            if let (Some(ui), Some(row)) = (weak.upgrade(), l.selected_row()) {
                if let Some(template) = t.get(row.index() as usize) {
                    ui.apply_configuration(template);
                    w.close();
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
        let window = gtk::Window::builder()
            .title(tr("Treffer exportieren", "Export Results"))
            .transient_for(&self.window)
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
        let save = gtk::Button::with_label(tr("Sichern …", "Save…"));
        body.append(&format);
        body.append(&selected);
        body.append(&save);
        let weak = Rc::downgrade(self);
        let w = window.clone();
        save.connect_clicked(move |_| {
            let Some(ui) = weak.upgrade() else { return };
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
                ui.status.set_text(tr(
                    "Ein Exportformat auswählen.",
                    "Select an export format.",
                ));
                return;
            };
            let indices = selected.is_active().then(|| {
                ui.selected()
                    .iter()
                    .filter_map(|hit| hit["index"].as_u64())
                    .collect()
            });
            let order = ui.run.borrow();
            match ui
                .model
                .export_current(ui.result_order(&order), format, indices)
            {
                Ok(value) => {
                    if let Ok(data) = base64::engine::general_purpose::STANDARD.decode(value) {
                        ui.save_bytes(tr("Treffer exportieren", "Export Results"), name, data);
                        w.close();
                    }
                }
                Err(error) => ui.status.set_text(&error),
            }
        });
        window.set_child(Some(&body));
        window.present();
    }
    fn save_bytes(self: &Rc<Self>, title: &str, name: &str, data: Vec<u8>) {
        let weak = Rc::downgrade(self);
        gtk::FileDialog::builder()
            .title(title)
            .initial_name(name)
            .build()
            .save(
                Some(&self.window),
                None::<&gio::Cancellable>,
                move |result| {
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
                },
            );
    }
    fn save_recording(self: &Rc<Self>) {
        match self.model.call(json!({"operation":"captureRecording","indices":self.selected().iter().filter_map(|v|v["index"].as_u64()).collect::<Vec<_>>()})) {
            Ok(value) => {
                if let Some(data) = value["data"]
                    .as_str()
                    .and_then(|s| base64::engine::general_purpose::STANDARD.decode(s).ok())
                {
                    self.save_bytes(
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
