use super::*;
use favenio_core::process::{self, Cancellation, Event, Record, SearchRun};

const VISIBLE_ROWS: usize = 10_000;

fn parse_record(line: &[u8]) -> Result<Record<Value, Value>, String> {
    let bad = || {
        tr(
            "Ungültiger Ordnervergleichs-Datensatz.",
            "Invalid folder comparison record.",
        )
        .to_owned()
    };
    let value: Value = serde_json::from_slice(line).map_err(|_| bad())?;
    if value["schemaVersion"] != 1 {
        return Err(bad());
    }
    match value["type"].as_str() {
        Some("folderComparison")
            if value["relativePathBytes"].is_string()
                && matches!(
                    value["status"].as_str(),
                    Some("equal" | "different" | "leftOnly" | "rightOnly" | "error")
                ) =>
        {
            Ok(Record::Hit(value))
        }
        Some("folderComparisonSummary")
            if value["complete"].is_boolean() && value["counts"].is_object() =>
        {
            Ok(Record::Report(value))
        }
        _ => Err(bad()),
    }
}

fn display_row(record: &Value) -> Option<String> {
    let status = match record["status"].as_str()? {
        "different" => tr("Verschieden", "Different"),
        "leftOnly" => tr("Nur links", "Left Only"),
        "rightOnly" => tr("Nur rechts", "Right Only"),
        "error" => tr("Fehler", "Error"),
        _ => return None,
    };
    let bytes = base64::engine::general_purpose::STANDARD
        .decode(record["relativePathBytes"].as_str()?)
        .ok()?;
    let path = std::ffi::OsString::from_vec(bytes);
    let path = display_os_path(&path);
    let message = record["message"]
        .as_str()
        .map(|message| format!(" · {message}"))
        .unwrap_or_default();
    Some(format!("{status} · {path}{message}\n"))
}

fn report_text(report: &Value) -> String {
    let complete = report["complete"] == true;
    let counts = &report["counts"];
    let mut report_text = format!(
        "{} · {} {} · {} {} · {} {} · {} {} · {} {} · {} {}",
        if complete {
            tr("Vergleich beendet", "Comparison Finished")
        } else {
            tr("Vergleich unvollständig", "Comparison Incomplete")
        },
        counts["equal"].as_u64().unwrap_or(0),
        tr("gleich", "equal"),
        counts["different"].as_u64().unwrap_or(0),
        tr("verschieden", "different"),
        counts["leftOnly"].as_u64().unwrap_or(0),
        tr("nur links", "left only"),
        counts["rightOnly"].as_u64().unwrap_or(0),
        tr("nur rechts", "right only"),
        counts["error"].as_u64().unwrap_or(0),
        tr("Fehler", "errors"),
        glib::format_size(report["readBytes"].as_u64().unwrap_or(0)),
        tr("gelesen", "read"),
    );
    if let Some(message) = report["message"].as_str() {
        report_text.push('\n');
        report_text.push_str(message);
    }
    report_text
}

impl Ui {
    pub(super) fn compare_folders(self: &Rc<Self>) {
        let window = gtk::Window::builder()
            .title(tr("Ordner vergleichen", "Compare Folders"))
            .transient_for(&self.window)
            .default_width(790)
            .default_height(530)
            .build();
        let body = column();
        body.set_margin_start(12);
        body.set_margin_end(12);
        body.set_margin_top(12);
        body.set_margin_bottom(12);
        let folders: [Rc<RefCell<Option<PathBuf>>>; 2] =
            std::array::from_fn(|_| Rc::new(RefCell::new(None)));
        let start = gtk::Button::with_label(tr("Vergleichen", "Compare"));
        start.add_css_class("suggested-action");
        start.set_sensitive(false);
        let stop = gtk::Button::with_label(tr("Stopp", "Stop"));
        stop.set_sensitive(false);
        let view = gtk::TextView::builder()
            .monospace(true)
            .editable(false)
            .wrap_mode(gtk::WrapMode::WordChar)
            .build();
        let output = view.buffer();
        body.append(
            &gtk::ScrolledWindow::builder()
                .vexpand(true)
                .child(&view)
                .build(),
        );
        let banner = label(tr(
            "Zwei Ordner wählen. Die Liste zeigt Unterschiede und Lesefehler.",
            "Choose two folders. The list shows differences and read errors.",
        ));
        banner.set_wrap(true);
        body.append(&banner);
        let active = Rc::new(RefCell::new(None::<SearchRun<Value, Value>>));
        let mut choosers = Vec::new();
        for (index, side) in [
            tr("Linker Ordner", "Left Folder"),
            tr("Rechter Ordner", "Right Folder"),
        ]
        .into_iter()
        .enumerate()
        {
            let line = row();
            let choose = gtk::Button::with_label(side);
            let caption = label(tr("Ordner auswählen …", "Choose Folder…"));
            caption.set_hexpand(true);
            caption.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
            line.append(&choose);
            line.append(&caption);
            body.append(&line);
            let parent = window.downgrade();
            let paths = folders.clone();
            let run = start.downgrade();
            let output = output.clone();
            let banner = banner.clone();
            let active = active.clone();
            choose.connect_clicked(move |_| {
                let paths = paths.clone();
                let caption = caption.clone();
                let run = run.clone();
                let output = output.clone();
                let banner = banner.clone();
                let active = active.clone();
                if let Some(parent) = parent.upgrade() {
                    gtk::FileDialog::builder()
                        .title(side)
                        .modal(true)
                        .build()
                        .select_folder(Some(&parent), None::<&gio::Cancellable>, move |answer| {
                            if let Some(path) = answer
                                .ok()
                                .and_then(|file| file.path())
                                .filter(|path| path.is_absolute() && active.borrow().is_none())
                            {
                                if paths[index].borrow().as_ref() != Some(&path) {
                                    output.set_text("");
                                    banner
                                        .set_text(tr("Bereit zum Vergleich.", "Ready to compare."));
                                }
                                let shown = display_os_path(path.as_os_str());
                                caption.set_text(&shown);
                                caption.set_tooltip_text(Some(&shown));
                                *paths[index].borrow_mut() = Some(path);
                                if let Some(run) = run.upgrade() {
                                    run.set_sensitive(
                                        paths.iter().all(|path| path.borrow().is_some()),
                                    );
                                }
                            }
                        });
                }
            });
            choosers.push(choose);
        }
        let buttons = row();
        buttons.append(&start);
        buttons.append(&stop);
        body.append(&buttons);

        let shown = Rc::new(std::cell::Cell::new(0));
        let weak = Rc::downgrade(self);
        let holder = active.clone();
        let banner_copy = banner.clone();
        let stop_copy = stop.clone();
        let text = output.clone();
        let count = shown.clone();
        let chooser_buttons = choosers.clone();
        start.connect_clicked(move |button| {
            let Some(ui) = weak.upgrade() else { return };
            let (left, right) = (folders[0].borrow(), folders[1].borrow());
            let (Some(left), Some(right)) = (left.as_ref(), right.as_ref()) else {
                return;
            };
            if holder.borrow().is_some() {
                return;
            }
            let mut command = ui.model.command();
            command
                .arg("--compare-folders")
                .arg(left)
                .arg(right)
                .arg("--json");
            match process::start(command, Cancellation::new(), parse_record) {
                Ok(run) => {
                    *holder.borrow_mut() = Some(run);
                    text.set_text("");
                    count.set(0);
                    banner_copy.set_text(tr("Vergleich läuft …", "Comparing…"));
                    button.set_sensitive(false);
                    for choose in &chooser_buttons {
                        choose.set_sensitive(false);
                    }
                    stop_copy.set_sensitive(true);
                }
                Err(error) => banner_copy.set_text(&error.to_string()),
            }
        });
        let holder = active.clone();
        let banner_copy = banner.clone();
        stop.connect_clicked(move |button| {
            if let Some(run) = holder.borrow().as_ref() {
                run.cancellation().cancel();
                button.set_sensitive(false);
                banner_copy.set_text(tr("Vergleich wird abgebrochen …", "Stopping comparison…"));
            }
        });
        let parent = window.downgrade();
        glib::timeout_add_local(Duration::from_millis(50), move || {
            if !parent.upgrade().is_some_and(|window| window.is_visible()) {
                active.borrow_mut().take();
                return glib::ControlFlow::Break;
            }
            let mut holder = active.borrow_mut();
            if let Some(run) = holder.as_ref() {
                for _ in 0..3 {
                    match run.try_next() {
                        Some(Event::Batch(mut packet)) => {
                            let mut rows = String::new();
                            for value in packet.batch().hits.iter().filter_map(display_row) {
                                if shown.get() == VISIBLE_ROWS {
                                    rows.push_str(tr(
                                        "Weitere Unterschiede sind in der Summe enthalten.\n",
                                        "Further differences are included in the totals.\n",
                                    ));
                                }
                                if shown.get() < VISIBLE_ROWS {
                                    rows.push_str(&value);
                                }
                                shown.set(shown.get() + 1);
                            }
                            if !rows.is_empty() {
                                output.insert(&mut output.end_iter(), &rows);
                            }
                        }
                        Some(Event::Finish(exit)) => {
                            let status = if run.cancellation().is_cancelled() {
                                tr(
                                    "Vergleich abgebrochen · unvollständig",
                                    "Comparison Cancelled · Incomplete",
                                )
                                .to_owned()
                            } else if let Some(report) =
                                exit.report.as_ref().filter(|_| !exit.signalled)
                            {
                                report_text(report)
                            } else {
                                exit.failure_text()
                            };
                            banner.set_text(&status);
                            holder.take();
                            start.set_sensitive(true);
                            for choose in &choosers {
                                choose.set_sensitive(true);
                            }
                            stop.set_sensitive(false);
                            break;
                        }
                        None => break,
                    }
                }
            }
            glib::ControlFlow::Continue
        });
        window.set_child(Some(&body));
        window.present();
    }
}
