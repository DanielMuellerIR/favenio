use super::*;

impl Ui {
    pub(super) fn show_archive_storage(self: &Rc<Self>) {
        let window = gtk::Window::builder()
            .title(tr("Temporärer Archivspeicher", "Temporary Archive Storage"))
            .transient_for(&self.window)
            .modal(true)
            .default_width(430)
            .build();
        let body = column();
        body.set_margin_start(12);
        body.set_margin_end(12);
        body.set_margin_top(12);
        body.set_margin_bottom(12);
        let explanation = label(tr(
            "Dateiaktionen und Vorschauen halten benötigte Dateien im Archivspeicher.",
            "File actions and previews retain the archive files they need.",
        ));
        explanation.set_wrap(true);
        let status = label("");
        status.set_wrap(true);
        let release =
            gtk::Button::with_label(tr("Ungenutzte Dateien freigeben", "Release Unused Files"));
        body.append(&explanation);
        body.append(&status);
        let actions = row();
        actions.append(&release);
        let close = gtk::Button::with_label(tr("Schließen", "Close"));
        let pane = window.downgrade();
        close.connect_clicked(move |_| {
            if let Some(window) = pane.upgrade() {
                window.close();
            }
        });
        actions.append(&close);
        body.append(&actions);
        let weak = Rc::downgrade(self);
        let pane = window.downgrade();
        let output = status.clone();
        release.connect_clicked(move |button| {
            if let (Some(ui), Some(pane)) = (weak.upgrade(), pane.upgrade()) {
                ui.measure_archive_storage(&pane, &output, button, true);
            }
        });
        window.set_child(Some(&body));
        window.present();
        self.measure_archive_storage(&window, &status, &release, false);
    }

    fn measure_archive_storage(
        &self,
        window: &gtk::Window,
        status: &gtk::Label,
        release: &gtk::Button,
        purge: bool,
    ) {
        release.set_sensitive(false);
        status.set_text(if purge {
            tr(
                "Archivspeicher wird freigegeben …",
                "Releasing archive storage…",
            )
        } else {
            tr(
                "Archivspeicher wird gemessen …",
                "Measuring archive storage…",
            )
        });
        let operation = self.model.0.borrow().cache_operation(purge);
        let (sender, receiver) = std::sync::mpsc::channel();
        if let Err(error) = std::thread::Builder::new()
            .name("favenio-archive-storage".into())
            .spawn(move || {
                let _ = sender.send(operation());
            })
        {
            status.set_text(&error.to_string());
            return;
        }
        let window = window.downgrade();
        let status = status.clone();
        let release = release.clone();
        glib::timeout_add_local(Duration::from_millis(40), move || {
            if !window.upgrade().is_some_and(|window| window.is_visible()) {
                return glib::ControlFlow::Break;
            }
            match receiver.try_recv() {
                Ok(value) => {
                    let allocated = glib::format_size_full(
                        value["allocatedBytes"].as_u64().unwrap_or(0),
                        glib::FormatSizeFlags::IEC_UNITS,
                    );
                    let reclaimable = glib::format_size_full(
                        value["reclaimableBytes"].as_u64().unwrap_or(0),
                        glib::FormatSizeFlags::IEC_UNITS,
                    );
                    let entries = value["reclaimableEntries"].as_u64().unwrap_or(0);
                    let mut summary = format!(
                        "{} · {allocated}\n{} · {reclaimable} · {entries} {}",
                        tr("Belegt", "In Use"),
                        tr("Freigebbar", "Reclaimable"),
                        tr("Dateien", "files"),
                    );
                    if purge {
                        let released = value["purgedEntries"].as_u64().unwrap_or(0);
                        let failed = value["failedEntries"].as_u64().unwrap_or(0);
                        summary.push_str(&format!(
                            "\n{released} {} · {failed} {}",
                            tr("freigegeben", "released"),
                            tr("fehlgeschlagen", "failed"),
                        ));
                    }
                    if value["incomplete"] == true {
                        summary
                            .push_str(tr("\nMessung unvollständig.", "\nMeasurement incomplete."));
                    }
                    status.set_text(&summary);
                    release.set_sensitive(entries != 0);
                    glib::ControlFlow::Break
                }
                Err(std::sync::mpsc::TryRecvError::Empty) => glib::ControlFlow::Continue,
                Err(std::sync::mpsc::TryRecvError::Disconnected) => {
                    status.set_text(tr(
                        "Archivspeicher konnte nicht gemessen werden.",
                        "Could not measure archive storage.",
                    ));
                    glib::ControlFlow::Break
                }
            }
        });
    }
}
