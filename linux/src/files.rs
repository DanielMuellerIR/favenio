use super::*;
use std::path::Path;

pub(super) struct PreviewJob {
    task: render::RenderTask,
    window: Option<gtk::Window>,
    epoch: u64,
    content: gtk::Box,
}
impl Ui {
    pub(super) fn file_action(self: &Rc<Self>, action: &str, hit: &Value, path: &Path) {
        let file = gio::File::for_path(path);
        match action {
            "open" => {
                if let Err(error) = gio::AppInfo::launch_default_for_uri(
                    &file.uri(),
                    None::<&gio::AppLaunchContext>,
                ) {
                    self.status.set_text(&error.to_string());
                }
            }
            "reveal" => {
                if let Ok(bus) = gio::bus_get_sync(gio::BusType::Session, None::<&gio::Cancellable>)
                {
                    let status = self.status.clone();
                    bus.call(
                        Some("org.freedesktop.FileManager1"),
                        "/org/freedesktop/FileManager1",
                        "org.freedesktop.FileManager1",
                        "ShowItems",
                        Some(&(vec![file.uri().to_string()], String::new()).to_variant()),
                        None,
                        gio::DBusCallFlags::NONE,
                        5000,
                        None::<&gio::Cancellable>,
                        move |result| {
                            if let Err(e) = result {
                                status.set_text(&if is_german() {
                                    format!("Dateimanager konnte die Datei nicht anzeigen: {e}")
                                } else {
                                    format!("File manager could not show the file: {e}")
                                });
                            }
                        },
                    );
                } else {
                    self.status.set_text(tr(
                        "Die Dateimanager-Schnittstelle ist nicht erreichbar.",
                        "The file manager interface is unavailable.",
                    ));
                }
            }
            "preview" => self.show_preview(hit, path),
            "open-with" => {
                let dialog = gtk::AppChooserDialog::for_content_type(
                    Some(&self.window),
                    gtk::DialogFlags::MODAL,
                    &file
                        .query_info(
                            "standard::content-type",
                            gio::FileQueryInfoFlags::NONE,
                            None::<&gio::Cancellable>,
                        )
                        .ok()
                        .and_then(|i| i.content_type())
                        .map(|s| s.to_string())
                        .unwrap_or_else(|| "application/octet-stream".into()),
                );
                let status = self.status.clone();
                dialog.connect_response(move |dialog, response| {
                    if response == gtk::ResponseType::Ok {
                        if let Some(app) = dialog.app_info() {
                            if let Err(e) = app
                                .launch(std::slice::from_ref(&file), None::<&gio::AppLaunchContext>)
                            {
                                status.set_text(&e.to_string());
                            }
                        }
                    }
                    dialog.close();
                });
                dialog.present();
            }
            _ => {}
        }
    }
    pub(super) fn trash(self: &Rc<Self>) {
        let selected = self.selected();
        if selected.is_empty() {
            return;
        }
        if selected.iter().any(|h| {
            h["raw"]
                .as_str()
                .and_then(|s| serde_json::from_str::<Value>(s).ok())
                .is_some_and(|v| {
                    v.get("hit").unwrap_or(&v)["archiveMembers"]
                        .as_array()
                        .is_some_and(|a| !a.is_empty())
                })
        }) {
            self.status.set_text(tr(
                "Archivmitglieder können nicht einzeln in den Papierkorb verschoben werden.",
                "Archive members cannot be moved to the Trash individually.",
            ));
            return;
        }
        let dialog = gtk::MessageDialog::builder()
            .transient_for(&self.window)
            .modal(true)
            .message_type(gtk::MessageType::Question)
            .text(if is_german() {
                format!(
                    "{} ausgewählte Dateien oder Ordner in den Papierkorb verschieben?",
                    selected.len()
                )
            } else {
                format!(
                    "Move {} selected files or folders to the Trash?",
                    selected.len()
                )
            })
            .build();
        dialog.add_button(tr("Abbrechen", "Cancel"), gtk::ResponseType::Cancel);
        dialog.add_button(
            tr("In den Papierkorb", "Move to Trash"),
            gtk::ResponseType::Ok,
        );
        let weak = Rc::downgrade(self);
        dialog.connect_response(move |dialog, response| {
            if response == gtk::ResponseType::Ok {
                if let Some(ui) = weak.upgrade() {
                    for hit in &selected {
                        let Some(path) = hit["pathBytes"]
                            .as_str()
                            .and_then(|s| base64::engine::general_purpose::STANDARD.decode(s).ok())
                            .map(|b| PathBuf::from(std::ffi::OsString::from_vec(b)))
                        else {
                            continue;
                        };
                        let file = gio::File::for_path(path);
                        let weak = Rc::downgrade(&ui);
                        let index = hit["index"].clone();
                        let run = ui.run.borrow().clone();
                        file.trash_async(
                            glib::Priority::DEFAULT,
                            None::<&gio::Cancellable>,
                            move |result| {
                                if let Some(ui) = weak.upgrade() {
                                    match result {
                                        Ok(()) if *ui.run.borrow() == run => {
                                            let _ = ui.model.call(
                                                json!({"operation":"remove","indices":[index]}),
                                            );
                                            ui.refresh_projection();
                                        }
                                        Ok(()) => {}
                                        Err(e) => ui.status.set_text(&if is_german() {
                                            format!("Papierkorb: {e}")
                                        } else {
                                            format!("Trash: {e}")
                                        }),
                                    }
                                }
                            },
                        );
                    }
                }
            }
            dialog.close();
        });
        dialog.present();
    }
    pub(super) fn show_preview(self: &Rc<Self>, hit: &Value, path: &Path) {
        if let Some(window) = self.preview_window.borrow_mut().take() {
            window.close();
        }
        if let Some(id) = self.preview_lease.borrow_mut().take() {
            let _ = self
                .model
                .call(json!({"operation":"release","actionID":id}));
        }
        let docked = self.evidence.enabled.is_active();
        let window = (!docked).then(|| {
            gtk::Window::builder()
                .title(hit["name"].as_str().unwrap_or(tr("Vorschau", "Preview")))
                .transient_for(&self.window)
                .default_width(800)
                .default_height(650)
                .build()
        });
        let body = if docked {
            let body = self.evidence.file.clone();
            while let Some(child) = body.first_child() {
                body.remove(&child);
            }
            body
        } else {
            let body = column();
            for set in [
                gtk::Widget::set_margin_top,
                gtk::Widget::set_margin_bottom,
                gtk::Widget::set_margin_start,
                gtk::Widget::set_margin_end,
            ] {
                set(body.upcast_ref(), 12);
            }
            body
        };
        let header = label(hit["path"].as_str().unwrap_or(""));
        header.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
        body.append(&header);
        let content = column();
        content.set_vexpand(true);
        content.append(&label(tr("Vorschau wird geladen …", "Loading preview…")));
        body.append(&content);
        let open = gtk::Button::with_label(tr(
            "In Standardanwendung öffnen",
            "Open in Default Application",
        ));
        let weak = Rc::downgrade(self);
        let source = hit.clone();
        open.connect_clicked(move |_| {
            if let Some(ui) = weak.upgrade() {
                ui.act_hits(vec![source.clone()], "open");
            }
        });
        body.append(&open);
        if hit["name"]
            .as_str()
            .is_some_and(|s| s.to_ascii_lowercase().ends_with(".pdf"))
        {
            let page = hit["documentPosition"]["page"].as_u64().unwrap_or(1);
            let navigation = row();
            let previous = gtk::Button::with_label(tr("Vorherige Seite", "Previous Page"));
            previous.set_sensitive(page > 1);
            let next = gtk::Button::with_label(tr("Nächste Seite", "Next Page"));
            next.set_sensitive(page < 512);
            navigation.append(&previous);
            navigation.append(&label(&if is_german() {
                format!("Seite {page}")
            } else {
                format!("Page {page}")
            }));
            navigation.append(&next);
            body.append(&navigation);
            for (button, target) in [(previous, page.saturating_sub(1)), (next, page + 1)] {
                let weak = Rc::downgrade(self);
                button.connect_clicked(move |_| {
                    if let Some(ui) = weak.upgrade() {
                        ui.preview_page.set(target);
                        ui.act("preview");
                    }
                });
            }
        }

        if let Some(window) = &window {
            let key = gtk::EventControllerKey::new();
            key.set_propagation_phase(gtk::PropagationPhase::Capture);
            let w = window.clone();
            let weak = Rc::downgrade(self);
            key.connect_key_pressed(move |_, key, _, _| {
                if key == gdk::Key::Down
                    || key == gdk::Key::Up
                    || key == gdk::Key::Right
                    || key == gdk::Key::Left
                {
                    if let Some(ui) = weak.upgrade() {
                        let current = (0..ui.results.store.n_items())
                            .find(|i| ui.results.selection.is_selected(*i))
                            .unwrap_or(0);
                        let direction = if key == gdk::Key::Down || key == gdk::Key::Right {
                            1
                        } else {
                            -1
                        };
                        let mut next = current as i32 + direction;
                        while next >= 0 && (next as u32) < ui.results.store.n_items() {
                            if let Some(object) = ui
                                .results
                                .store
                                .item(next as u32)
                                .and_downcast::<glib::BoxedAnyObject>()
                            {
                                if object.borrow::<Value>()["kind"] != "group" {
                                    ui.results.selection.select_item(next as u32, true);
                                    ui.act("preview");
                                    break;
                                }
                            }
                            next += direction;
                        }
                    }
                    return glib::Propagation::Stop;
                }

                if key == gdk::Key::Escape || key == gdk::Key::space {
                    w.close();
                    glib::Propagation::Stop
                } else {
                    glib::Propagation::Proceed
                }
            });
            window.add_controller(key);
            window.set_child(Some(&body));
            window.present();
            *self.preview_window.borrow_mut() = Some(window.clone());
        }
        let encoding = self.selected_encoding();
        let page = hit["documentPosition"]["page"].as_u64().unwrap_or(1);
        let epoch = self.preview_epoch.get();
        self.preview_jobs
            .borrow_mut()
            .retain(|job| job.epoch == epoch);
        let proof = hit["raw"]
            .as_str()
            .and_then(|raw| render::RegionProof::from_hit(raw, page));
        match render::RenderTask::start(path, encoding, page, 1800, proof) {
            Ok(task) => self.preview_jobs.borrow_mut().push(PreviewJob {
                task,
                window,
                epoch,
                content,
            }),
            Err(error) => self.status.set_text(&error),
        }
    }
    pub(super) fn update_docked_preview(self: &Rc<Self>) {
        if !self.evidence.enabled.is_active() || self.evidence.notebook.current_page() != Some(0) {
            return;
        }
        let current = self.preview_docked_id.borrow().clone();
        if current.is_some() {
            if let Some(hit) = self.selected().first() {
                if hit["id"].as_str() != current.as_deref() {
                    self.act("preview");
                }
            } else {
                self.dismiss_docked_preview();
            }
        }
    }

    pub(super) fn dismiss_docked_preview(&self) {
        if self.preview_docked_id.borrow_mut().take().is_some() {
            self.preview_epoch.set(self.preview_epoch.get() + 1);
            if let Some(id) = self.preview_lease.borrow_mut().take() {
                let _ = self
                    .model
                    .call(json!({"operation":"release","actionID":id}));
            }
        }
        self.docked_notice(tr(
            "Dateivorschau mit Leertaste öffnen.",
            "Press Space to preview the file.",
        ));
    }

    pub(super) fn docked_notice(&self, message: &str) {
        while let Some(child) = self.evidence.file.first_child() {
            self.evidence.file.remove(&child);
        }
        let notice = label(message);
        notice.set_wrap(true);
        self.evidence.file.append(&notice);
    }

    pub(super) fn poll_previews(&self) {
        self.preview_jobs.borrow_mut().retain(|job| {
            if job.epoch != self.preview_epoch.get()
                || job
                    .window
                    .as_ref()
                    .is_some_and(|window| !window.is_visible())
            {
                return false;
            }
            if let Ok(result) = job.task.receiver.try_recv() {
                while let Some(child) = job.content.first_child() {
                    job.content.remove(&child);
                }
                match result {
                    Ok(value) if value["kind"] == "image" => {
                        if let Some(path) = value["path"].as_str() {
                            show_rendered_image(&job.content, path, &value);
                        }
                    }
                    Ok(value) => {
                        let view = gtk::TextView::builder()
                            .editable(false)
                            .wrap_mode(gtk::WrapMode::WordChar)
                            .build();
                        if value["kind"] == "text" {
                            view.add_css_class("favenio-code");
                        }
                        view.buffer().set_text(
                            value["text"].as_str().unwrap_or(tr(
                                "Keine Vorschau verfügbar.",
                                "No preview available.",
                            )),
                        );
                        job.content.append(
                            &gtk::ScrolledWindow::builder()
                                .vexpand(true)
                                .child(&view)
                                .build(),
                        );
                        if value["truncated"] == true {
                            job.content.append(&label(tr(
                                "Vorschau auf 256 KiB begrenzt.",
                                "Preview limited to 256 KiB.",
                            )));
                        }
                    }
                    Err(error) => job.content.append(&label(&error)),
                }
            }
            true
        });
        if self
            .preview_window
            .borrow()
            .as_ref()
            .is_some_and(|w| !w.is_visible())
        {
            self.preview_window.borrow_mut().take();
            if let Some(id) = self.preview_lease.borrow_mut().take() {
                let _ = self
                    .model
                    .call(json!({"operation":"release","actionID":id}));
            }
        }
    }
}

fn show_rendered_image(body: &gtk::Box, path: &str, result: &Value) {
    let Ok(texture) = gdk::Texture::from_filename(path) else {
        body.append(&label(tr(
            "Bildvorschau nicht lesbar.",
            "Image preview could not be read.",
        )));
        return;
    };
    let picture = gtk::Picture::for_paintable(&texture);
    picture.set_can_shrink(true);
    picture.set_content_fit(gtk::ContentFit::Contain);
    picture.set_vexpand(true);
    let Ok([x, y, width, height]) =
        serde_json::from_value::<[f64; 4]>(result["verifiedRegion"].clone())
    else {
        body.append(&picture);
        if result["regionSourceChanged"] == true {
            body.append(&label(tr(
                "Quelle verändert. Für eine OCR-Markierung neu suchen.",
                "Source changed. Search again to mark the OCR region.",
            )));
        }
        return;
    };
    let overlay = gtk::Overlay::new();
    overlay.set_child(Some(&picture));
    let highlight = gtk::DrawingArea::new();
    highlight.set_can_target(false);
    let (natural_width, natural_height) = (f64::from(texture.width()), f64::from(texture.height()));
    highlight.set_draw_func(move |_, cr, available_width, available_height| {
        let (available_width, available_height) =
            (f64::from(available_width), f64::from(available_height));
        let scale = (available_width / natural_width).min(available_height / natural_height);
        let (image_width, image_height) = (natural_width * scale, natural_height * scale);
        let x = (available_width - image_width) / 2.0 + x * image_width;
        let y = (available_height - image_height) / 2.0 + (1.0 - y - height) * image_height;
        cr.rectangle(x, y, width * image_width, height * image_height);
        cr.set_source_rgba(1.0, 0.72, 0.13, 0.26);
        let _ = cr.fill_preserve();
        cr.set_source_rgb(0.75, 0.36, 0.06);
        cr.set_line_width(2.0);
        let _ = cr.stroke();
    });
    overlay.add_overlay(&highlight);
    overlay.set_vexpand(true);
    body.append(&overlay);
    body.append(&label(tr(
        "Ungefährer OCR-Bereich · Quellstand geprüft",
        "Approximate OCR Region · Source Verified",
    )));
}
