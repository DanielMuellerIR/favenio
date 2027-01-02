use super::*;
use favenio_core::duplicates::DuplicateEvent;
use std::collections::HashSet;

const MAXIMUM_HITS: usize = 2_000;
const MAXIMUM_BYTES: usize = 8 * 1024 * 1024;

fn mark_size(hit: &Value) -> usize {
    ["id", "name", "path", "pathBytes", "raw"]
        .iter()
        .filter_map(|field| hit[*field].as_str())
        .map(str::len)
        .sum::<usize>()
        + 256
}

fn add_marks(marks: &mut Vec<Value>, hits: Vec<Value>) -> (usize, bool) {
    let mut ids: HashSet<_> = marks
        .iter()
        .filter_map(|hit| hit["id"].as_str().map(str::to_owned))
        .collect();
    let mut bytes = marks.iter().map(mark_size).sum::<usize>();
    let mut added = Vec::new();
    let mut limited = false;
    for hit in hits {
        let Some(id) = hit["id"].as_str() else {
            continue;
        };
        if ids.contains(id) {
            continue;
        }
        if marks.len() + added.len() == MAXIMUM_HITS {
            limited = true;
            break;
        }
        let size = mark_size(&hit);
        if size > MAXIMUM_BYTES - bytes {
            limited = true;
            continue;
        }
        bytes += size;
        ids.insert(id.to_owned());
        added.push(json!({
            "id": hit["id"],
            "name": hit["name"],
            "path": hit["path"],
            "pathBytes": hit["pathBytes"],
            "openable": hit["openable"],
            "archived": hit["identity"]["archiveMembers"]
                .as_array()
                .is_some_and(|members| !members.is_empty()),
            "raw": hit["raw"],
        }));
    }
    let count = added.len();
    marks.splice(0..0, added);
    (count, limited)
}

fn visible_rows(list: &gtk::ListBox, hits: &[Value]) {
    while let Some(row) = list.first_child() {
        list.remove(&row);
    }
    for hit in hits {
        let name = label(hit["name"].as_str().unwrap_or(""));
        name.set_ellipsize(gtk::pango::EllipsizeMode::End);
        let path = label(hit["path"].as_str().unwrap_or(""));
        path.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
        path.add_css_class("dim-label");
        let body = column();
        body.set_spacing(2);
        body.append(&name);
        body.append(&path);
        body.set_tooltip_text(hit["path"].as_str());
        list.append(&body);
    }
}

impl Ui {
    pub(super) fn add_saved_results(&self, hits: Vec<Value>) {
        let (count, limited) = add_marks(&mut self.saved_results.borrow_mut(), hits);
        let message = if is_german() {
            format!("{count} Treffer in die Merkliste aufgenommen.")
        } else {
            format!("{count} results added to Saved Results.")
        };
        let limit = if limited {
            tr(
                " Die Merkliste hat ihre Grenze erreicht.",
                " Saved Results has reached its limit.",
            )
        } else {
            ""
        };
        self.status.set_text(&format!("{message}{limit}"));
    }

    pub(super) fn show_saved_results(self: &Rc<Self>) {
        let window = gtk::Window::builder()
            .title(tr("Merkliste", "Saved Results"))
            .transient_for(&self.window)
            .modal(true)
            .default_width(800)
            .default_height(440)
            .build();
        let body = column();
        body.set_margin_start(12);
        body.set_margin_end(12);
        body.set_margin_top(12);
        body.set_margin_bottom(12);
        let list = gtk::ListBox::new();
        list.set_selection_mode(gtk::SelectionMode::Multiple);
        let hits = self.saved_results.borrow();
        let issue = label(if hits.is_empty() {
            tr(
                "Über das Kontextmenü der Trefferliste lassen sich Dateien merken.",
                "Use the result context menu to save files.",
            )
        } else {
            tr(
                "Die Merkliste gilt für diese Sitzung. Ohne Auswahl verwenden Export und Dublettenprüfung die ganze Liste.",
                "Saved Results lasts for this session. With no selection, export and duplicate check use the whole list.",
            )
        });
        issue.set_wrap(true);
        visible_rows(&list, &hits);
        drop(hits);
        body.append(
            &gtk::ScrolledWindow::builder()
                .child(&list)
                .vexpand(true)
                .build(),
        );
        body.append(&issue);
        let commands = row();
        for (command, title) in [
            ("open", tr("Öffnen", "Open")),
            ("reveal-source", tr("Quelle zeigen", "Show Source")),
            ("copy", tr("Pfad kopieren", "Copy Path")),
            ("unmark", tr("Entfernen", "Remove")),
            ("export", tr("Export …", "Export…")),
            ("duplicates", tr("Dubletten …", "Duplicates…")),
        ] {
            let button = gtk::Button::with_label(title);
            let weak = Rc::downgrade(self);
            let window = window.downgrade();
            let list = list.clone();
            let issue = issue.clone();
            button.connect_clicked(move |button| {
                let (Some(ui), Some(window)) = (weak.upgrade(), window.upgrade()) else {
                    return;
                };
                let hits = ui.saved_results.borrow();
                let mut selection: Vec<_> = list
                    .selected_rows()
                    .iter()
                    .filter_map(|row| hits.get(row.index() as usize).cloned())
                    .collect();
                if selection.is_empty() && matches!(command, "export" | "duplicates") {
                    selection.clone_from(&hits);
                }
                drop(hits);
                if selection.is_empty() {
                    issue.set_text(tr(
                        "Zuerst einen Eintrag auswählen.",
                        "Select an entry first.",
                    ));
                    return;
                }
                match command {
                    "unmark" => {
                        let ids: HashSet<_> = selection
                            .iter()
                            .filter_map(|hit| hit["id"].as_str())
                            .collect();
                        let mut hits = ui.saved_results.borrow_mut();
                        hits.retain(|hit| !hit["id"].as_str().is_some_and(|id| ids.contains(id)));
                        visible_rows(&list, &hits);
                        issue
                            .set_text(tr("Aus Merkliste entfernt.", "Removed from Saved Results."));
                    }
                    "export" => ui.show_export_dialog(&window, Some(selection)),
                    "duplicates" => ui.check_saved_duplicates(&window, selection, button, &issue),
                    _ => ui.act_hits(selection, command),
                }
            });
            commands.append(&button);
        }
        let close = gtk::Button::with_label(tr("Schließen", "Close"));
        let weak = window.downgrade();
        close.connect_clicked(move |_| {
            if let Some(window) = weak.upgrade() {
                window.close();
            }
        });
        commands.append(&close);
        body.append(&commands);
        window.set_child(Some(&body));
        window.present();
    }

    fn check_saved_duplicates(
        &self,
        window: &gtk::Window,
        hits: Vec<Value>,
        button: &gtk::Button,
        issue: &gtk::Label,
    ) {
        let (send, receive) = std::sync::mpsc::channel();
        let rows = hits.iter().filter_map(|hit| hit["raw"].as_str());
        let job = match self.model.duplicate_job(rows, move |event| {
            let _ = send.send(event);
        }) {
            Ok(job) => job,
            Err(error) => {
                issue.set_text(&error);
                return;
            }
        };
        button.set_sensitive(false);
        issue.set_text(tr("Dublettenprüfung läuft …", "Checking for duplicates…"));
        let window = window.downgrade();
        let button = button.clone();
        let issue = issue.clone();
        glib::timeout_add_local(Duration::from_millis(80), move || {
            // Der Job wird beim Schließen der Liste zusammen mit dem Timer verworfen.
            let _job = &job;
            let Some(window) = window.upgrade().filter(|window| window.is_visible()) else {
                return glib::ControlFlow::Break;
            };
            for _ in 0..10 {
                match receive.try_recv() {
                    Ok(DuplicateEvent::Progress { done, total, .. }) => {
                        let status = tr("Dublettenprüfung", "Duplicate Check");
                        issue.set_text(&format!("{status} · {done} / {total}"));
                    }
                    Ok(DuplicateEvent::Result(result)) => {
                        button.set_sensitive(true);
                        issue
                            .set_text(tr("Dublettenprüfung beendet.", "Duplicate check finished."));
                        Self::show_duplicate_report(&window, &result, |index| {
                            let hit = hits.get(index)?;
                            Some((hit["path"].as_str()?.to_owned(), hit["archived"] == true))
                        });
                        return glib::ControlFlow::Break;
                    }
                    Ok(DuplicateEvent::Error(error)) => {
                        button.set_sensitive(true);
                        issue.set_text(&error);
                        return glib::ControlFlow::Break;
                    }
                    Err(std::sync::mpsc::TryRecvError::Empty) => break,
                    Err(std::sync::mpsc::TryRecvError::Disconnected) => {
                        button.set_sensitive(true);
                        issue.set_text(tr("Dublettenprüfung beendet.", "Duplicate check ended."));
                        return glib::ControlFlow::Break;
                    }
                }
            }
            glib::ControlFlow::Continue
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn marks_deduplicate_and_respect_session_limits() {
        let mut marks = Vec::new();
        let same = json!({"id":"same","raw":"payload"});
        assert_eq!(add_marks(&mut marks, vec![same.clone(), same]), (1, false));
        let oversized = json!({"id":"large","raw":"x".repeat(MAXIMUM_BYTES)});
        let remaining = (0..MAXIMUM_HITS).map(|id| json!({"id":id.to_string(),"raw":""}));
        assert_eq!(
            add_marks(
                &mut marks,
                std::iter::once(oversized).chain(remaining).collect()
            ),
            (MAXIMUM_HITS - 1, true)
        );
        assert_eq!(marks.len(), MAXIMUM_HITS);
        assert!(marks.iter().all(|hit| hit["id"] != "large"));
    }
}
