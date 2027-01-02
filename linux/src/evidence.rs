use super::*;

pub(super) struct EvidencePane {
    pub enabled: gtk::CheckButton,
    pub placement: gtk::DropDown,
    pub split: gtk::Paned,
    pub notebook: gtk::Notebook,
    pub file: gtk::Box,
    details: gtk::Label,
    query: gtk::DropDown,
    changing_query: std::cell::Cell<bool>,
    previous: gtk::Button,
    next: gtk::Button,
    context: gtk::Button,
    cancel: gtk::Button,
    pub text: gtk::TextView,
    pub restart: gtk::Button,
}

impl EvidencePane {
    pub fn new(results: &gtk::Overlay, body: &gtk::Box) -> Self {
        let preview_enabled =
            gtk::CheckButton::with_label(tr("Vorschau & Details", "Preview & Details"));
        let placement =
            gtk::DropDown::from_strings(&[tr("Unten", "Below"), tr("Seitlich", "At the Side")]);
        placement.set_tooltip_text(Some(tr("Position der Vorschau", "Preview Placement")));
        placement.set_sensitive(false);
        let switches = row();
        switches.append(&preview_enabled);
        switches.append(&placement);
        body.append(&switches);
        let split = gtk::Paned::builder()
            .orientation(gtk::Orientation::Vertical)
            .start_child(results)
            .resize_start_child(true)
            .shrink_start_child(false)
            .resize_end_child(false)
            .shrink_end_child(false)
            .wide_handle(true)
            .vexpand(true)
            .build();
        preview_enabled.set_active(false);
        let navigation = column();
        let buttons = row();
        let evidence_query = gtk::DropDown::from_strings(&[tr("Fundstelle", "Match")]);
        let previous_evidence = icon_button(
            "go-previous-symbolic",
            tr("Vorherige Fundstelle", "Previous Match"),
        );
        let next_evidence = icon_button("go-next-symbolic", tr("Nächste Fundstelle", "Next Match"));
        let context_evidence =
            icon_button("view-more-symbolic", tr("Mehr Kontext", "More Context"));
        let cancel_evidence = icon_button(
            "process-stop-symbolic",
            tr("Nachladen abbrechen", "Cancel Loading"),
        );
        navigation.append(&evidence_query);
        for button in [
            &previous_evidence,
            &next_evidence,
            &context_evidence,
            &cancel_evidence,
        ] {
            buttons.append(button);
        }
        navigation.append(&buttons);
        let (scroll, preview) = editor(90);
        scroll.set_vexpand(true);
        preview.set_editable(false);
        let preview_restart =
            gtk::Button::with_label(tr("Mit Vorschau neu suchen", "Search Again with Preview"));

        let evidence = column();
        evidence.append(&navigation);
        evidence.append(&scroll);
        evidence.append(&preview_restart);

        let file = column();
        file.append(&label(tr(
            "Dateivorschau mit Leertaste öffnen.",
            "Press Space to preview the file.",
        )));
        let details = label("");
        details.set_wrap(true);
        details.set_selectable(true);
        details.set_valign(gtk::Align::Start);
        let detail_scroll = gtk::ScrolledWindow::builder()
            .child(&details)
            .vexpand(true)
            .build();
        let notebook = gtk::Notebook::new();
        notebook.append_page(&file, Some(&label(tr("Datei", "File"))));
        notebook.append_page(&evidence, Some(&label(tr("Fundstelle", "Match"))));
        notebook.append_page(&detail_scroll, Some(&label(tr("Details", "Details"))));
        notebook.set_size_request(200, 124);
        split.set_end_child(Some(&notebook));
        let pane = Self {
            enabled: preview_enabled,
            placement,
            split,
            notebook,
            file,
            details,
            query: evidence_query,
            changing_query: std::cell::Cell::new(false),
            previous: previous_evidence,
            next: next_evidence,
            context: context_evidence,
            cancel: cancel_evidence,
            text: preview,
            restart: preview_restart,
        };
        pane.notebook.set_visible(false);
        pane
    }

    fn place(&self) {
        let side = self.placement.selected() == 1;
        self.split.set_orientation(if side {
            gtk::Orientation::Horizontal
        } else {
            gtk::Orientation::Vertical
        });
        let length = if side {
            self.split.width()
        } else {
            self.split.height()
        };
        if length > 0 {
            self.split
                .set_position((length - if side { 340 } else { 220 }).max(180));
        }
    }

    pub fn show_controls(&self, visible: bool) {
        self.notebook.set_visible(visible);
        self.placement.set_sensitive(visible);
        if visible {
            self.place();
        }
    }

    fn show_details(&self, hit: Option<&Value>) {
        let Some(hit) = hit else {
            self.details
                .set_text(tr("Treffer auswählen.", "Select a hit."));
            return;
        };
        let mut lines = vec![
            hit["name"].as_str().unwrap_or("").to_owned(),
            hit["path"].as_str().unwrap_or("").to_owned(),
        ];
        for (key, title) in [
            ("type", tr("Typ", "Type")),
            ("size", tr("Größe", "Size")),
            ("dimensions", tr("Maße", "Dimensions")),
            ("modified", tr("Geändert", "Modified")),
            ("created", tr("Erstellt", "Created")),
            ("location", tr("Fundstelle", "Match")),
        ] {
            let value = match key {
                "size" => hit[key]
                    .as_u64()
                    .map(|size| glib::format_size(size).to_string()),
                "modified" | "created" => hit[key]
                    .as_f64()
                    .and_then(|seconds| {
                        glib::DateTime::from_unix_local(seconds.floor() as i64).ok()
                    })
                    .and_then(|time| time.format("%x %H:%M").ok())
                    .map(|text| text.to_string()),
                _ => hit[key]
                    .as_str()
                    .filter(|value| !value.is_empty())
                    .map(str::to_owned),
            };
            if let Some(value) = value {
                lines.push(format!("{title} · {value}"));
            }
        }
        let text = lines.join(
            "
",
        );
        if self.details.text() != text {
            self.details.set_text(&text);
        }
    }
}

fn icon_button(icon: &str, title: &str) -> gtk::Button {
    let button = gtk::Button::from_icon_name(icon);
    button.set_tooltip_text(Some(title));
    button.update_property(&[gtk::accessible::Property::Label(title)]);
    button
}

pub(super) fn connect_navigation(ui: &Rc<Ui>) {
    let weak = Rc::downgrade(ui);
    ui.evidence.placement.connect_selected_notify(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.evidence.place();
        }
    });
    for (button, delta, context) in [
        (&ui.evidence.previous, -1, false),
        (&ui.evidence.next, 1, false),
        (&ui.evidence.context, 0, true),
    ] {
        let weak = Rc::downgrade(ui);
        button.connect_clicked(move |_| {
            if let Some(ui) = weak.upgrade() {
                ui.navigate_evidence(delta, context);
            }
        });
    }
    let weak = Rc::downgrade(ui);
    ui.evidence.cancel.connect_clicked(move |_| {
        if let Some(ui) = weak.upgrade() {
            let _ = ui.model.call(json!({"operation":"cancelPreview"}));
            ui.evidence_load.borrow_mut().take();
            ui.status.set_text(tr(
                "Nachladen abgebrochen. Bisheriger Beleg bleibt erhalten.",
                "Loading cancelled. Previous evidence remains intact.",
            ));
        }
    });
    let weak = Rc::downgrade(ui);
    ui.evidence.query.connect_selected_notify(move |_| {
        if let Some(ui) = weak
            .upgrade()
            .filter(|ui| !ui.evidence.changing_query.get())
        {
            ui.evidence_occurrence.set(0);
            ui.evidence_at_end.set(false);
            let _ = ui.model.call(json!({"operation":"cancelPreview"}));
            ui.evidence_load.borrow_mut().take();
            if let Some(hit) = ui.selected().first() {
                ui.render_evidence(&hit["preview"]);
            }
        }
    });
}

impl Ui {
    pub(super) fn update_preview(&self) {
        let hit = self
            .evidence
            .enabled
            .is_active()
            .then(|| self.selected())
            .and_then(|hits| hits.into_iter().next());
        self.evidence.show_details(hit.as_ref());
        let Some(hit) = hit else {
            if self.evidence_identity.borrow_mut().take().is_some() {
                let _ = self.model.call(json!({"operation":"cancelPreview"}));
                self.evidence_load.borrow_mut().take();
            }
            let prompt = if self.evidence.enabled.is_active() {
                tr("Treffer auswählen.", "Select a hit.")
            } else {
                ""
            };
            let buffer = self.evidence.text.buffer();
            if buffer.text(&buffer.start_iter(), &buffer.end_iter(), false) != prompt {
                buffer.set_text(prompt);
            }
            return;
        };
        let id = hit["id"].as_str().unwrap_or("");
        if self.evidence_identity.borrow().as_deref() == Some(id) {
            return;
        }
        let _ = self.model.call(json!({"operation":"cancelPreview"}));
        self.evidence_load.borrow_mut().take();
        self.evidence_occurrence.set(0);
        self.evidence_at_end.set(false);
        *self.evidence_identity.borrow_mut() = Some(id.to_owned());
        let labels = hit["preview"]["snippets"]
            .as_array()
            .map(|values| {
                values
                    .iter()
                    .enumerate()
                    .map(|(index, s)| {
                        format!(
                            "{} · {}",
                            index + 1,
                            s["label"].as_str().unwrap_or(tr("Fundstelle", "Match"))
                        )
                    })
                    .collect::<Vec<_>>()
            })
            .unwrap_or_default();
        self.evidence.changing_query.set(true);
        self.evidence.query.set_model(Some(&gtk::StringList::new(
            &labels.iter().map(String::as_str).collect::<Vec<_>>(),
        )));
        self.evidence.query.set_selected(0);
        self.evidence.changing_query.set(false);
        match self
            .model
            .call(json!({"operation":"previewStatus","raw":hit["raw"]}))
        {
            Ok(value) => self.render_evidence(&value["preview"]),
            Err(error) => self.evidence.text.buffer().set_text(&error),
        }
    }
    pub(super) fn render_evidence(&self, preview: &Value) {
        let snippets = preview["snippets"].as_array().cloned().unwrap_or_default();
        let buffer = self.evidence.text.buffer();
        buffer.set_text("");
        let tag = buffer.tag_table().lookup("evidence").unwrap_or_else(|| {
            let tag = gtk::TextTag::builder()
                .name("evidence")
                .background("#f5cc61")
                .foreground("#241e00")
                .build();
            buffer.tag_table().add(&tag);
            tag
        });
        let context = preview["navigation"]["contextLines"]
            .as_array()
            .cloned()
            .unwrap_or_default();
        let append_context = |line: &Value| {
            let mut end = buffer.end_iter();
            let text = if is_german() {
                format!(
                    "Kontext · Zeile {}\n{}\n\n",
                    line["line"],
                    line["text"].as_str().unwrap_or("")
                )
            } else {
                format!(
                    "Context · Line {}\n{}\n\n",
                    line["line"],
                    line["text"].as_str().unwrap_or("")
                )
            };
            buffer.insert(&mut end, &text);
        };
        let first = snippets
            .first()
            .and_then(|s| s["line"].as_u64())
            .unwrap_or(0);
        for line in &context {
            if line["line"].as_u64().unwrap_or(0) < first {
                append_context(line)
            }
        }
        for snippet in &snippets {
            let mut end = buffer.end_iter();
            let position = snippet["positionTitle"]
                .as_str()
                .map(str::to_owned)
                .unwrap_or_else(|| {
                    if is_german() {
                        format!("Zeile {}", snippet["line"])
                    } else {
                        format!("Line {}", snippet["line"])
                    }
                });
            buffer.insert(
                &mut end,
                &format!(
                    "{} · {}\n",
                    snippet["label"]
                        .as_str()
                        .unwrap_or(tr("Fundstelle", "Match")),
                    position
                ),
            );
            if snippet["documentPosition"]["confidence"].is_number() {
                let mut end = buffer.end_iter();
                let ocr_line = if is_german() {
                    format!(
                        "OCR · Modellwert {} · ungefähre Region {}\n",
                        snippet["documentPosition"]["confidence"],
                        snippet["documentPosition"]["region"]
                    )
                } else {
                    format!(
                        "OCR · Model score {} · approximate region {}\n",
                        snippet["documentPosition"]["confidence"],
                        snippet["documentPosition"]["region"]
                    )
                };
                buffer.insert(&mut end, &ocr_line);
            }
            let base = buffer.end_iter().offset();
            let value = snippet["text"].as_str().unwrap_or("");
            let mut end = buffer.end_iter();
            buffer.insert(&mut end, value);
            let utf16_to_char = |offset: u64| {
                let mut units = 0;
                let mut chars = 0;
                for character in value.chars() {
                    if units >= offset {
                        break;
                    }
                    units += character.len_utf16() as u64;
                    chars += 1;
                }
                chars
            };
            if let (Some(location), Some(length)) =
                (snippet["location"].as_u64(), snippet["length"].as_u64())
            {
                buffer.apply_tag(
                    &tag,
                    &buffer.iter_at_offset(base + utf16_to_char(location)),
                    &buffer.iter_at_offset(base + utf16_to_char(location + length)),
                );
            }
            let mut end = buffer.end_iter();
            buffer.insert(&mut end, "\n\n");
        }
        let last = snippets
            .last()
            .and_then(|s| s["line"].as_u64())
            .unwrap_or(u64::MAX);
        for line in &context {
            if line["line"].as_u64().unwrap_or(0) > last {
                append_context(line)
            }
        }
        if preview["status"] != "ready" {
            buffer.set_text(tr(
                "Kein positiver Inhaltsbeleg für diesen Treffer.",
                "No positive content evidence for this hit.",
            ));
        }
    }
    pub(super) fn navigate_evidence(&self, delta: i32, context: bool) {
        if self.evidence_load.borrow().is_some() || (delta > 0 && self.evidence_at_end.get()) {
            return;
        }
        let selected = self.selected();
        let Some(hit) = selected.first() else { return };
        let occurrence = (self.evidence_occurrence.get() as i64 + i64::from(delta)).max(0) as u64;
        match self.model.call(json!({"operation":"loadPreview","raw":hit["raw"],"queryIndex":self.evidence.query.selected(),"occurrence":occurrence,"context":context})){
            Ok(value)=>{*self.evidence_load.borrow_mut()=value["loadID"].as_str().map(str::to_owned);self.status.set_text(tr("Fundstelle wird geladen …", "Loading match…"));},Err(error)=>self.status.set_text(&error)
        }
    }
    pub(super) fn preview_event(&self, event: &Value) {
        if self.evidence_load.borrow().as_deref() != event["loadID"].as_str()
            || self.selected().first().map(|h| &h["id"]) != Some(&event["identity"])
        {
            return;
        }
        self.evidence_load.borrow_mut().take();
        if let Some(error) = event["error"].as_str() {
            self.status.set_text(error);
            return;
        }
        let preview = &event["preview"];
        let reason = preview["navigation"]["reason"].as_str().unwrap_or("");
        if preview["status"] == "ready" {
            self.evidence_occurrence
                .set(preview["navigation"]["occurrence"].as_u64().unwrap_or(0));
            self.render_evidence(preview);
        }
        self.evidence_at_end.set(reason == "end");
        self.status.set_text(&match reason {
            "ready" => {
                let number = self.evidence_occurrence.get() + 1;
                if is_german() {
                    format!("Fundstelle {number} · Quellstand geprüft")
                } else {
                    format!("Match {number} · Source state verified")
                }
            }
            "end" => tr("Keine weitere Fundstelle.", "No further match.").into(),
            "readLimit" => tr(
                "Nachladegrenze erreicht · höchstens 64 MiB / drei Sekunden im Leser",
                "Loading limit reached · at most 64 MiB / three seconds in reader",
            )
            .into(),
            "documentUnavailable" => {
                let detail = preview["navigation"]["documentMessage"]
                    .as_str()
                    .unwrap_or(tr("Leser nicht verfügbar", "Reader unavailable"));
                if is_german() {
                    format!("Dokument nicht nachladbar: {detail}")
                } else {
                    format!("Document cannot be loaded: {detail}")
                }
            }
            other => {
                if is_german() {
                    format!("Nachladen: {other}")
                } else {
                    format!("Reloading: {other}")
                }
            }
        });
    }
}
