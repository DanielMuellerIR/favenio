use super::*;

impl Ui {
    pub(super) fn install_result_menu(self: &Rc<Self>, factory: &gtk::SignalListItemFactory) {
        let weak = Rc::downgrade(self);
        factory.connect_setup(move |_, object| {
            let Some(item) = object.downcast_ref::<gtk::ListItem>() else {
                return;
            };
            let Some(child) = item.child() else {
                return;
            };
            let gesture = gtk::GestureClick::new();
            gesture.set_button(3);
            let weak = weak.clone();
            let item = item.downgrade();
            gesture.connect_pressed(move |gesture, _, x, y| {
                let (Some(ui), Some(item)) = (weak.upgrade(), item.upgrade()) else {
                    return;
                };
                let position = item.position();
                let Some(value) = item.item().and_downcast::<glib::BoxedAnyObject>() else {
                    return;
                };
                if value.borrow::<Value>()["kind"] == "group" {
                    return;
                }
                if !ui.results.selection.is_selected(position) {
                    ui.results.selection.select_item(position, true);
                }
                if let Some(child) = item.child() {
                    ui.result_menu(&child, x, y);
                    gesture.set_state(gtk::EventSequenceState::Claimed);
                }
            });
            child.add_controller(gesture);
        });
    }
    fn result_menu(self: &Rc<Self>, widget: &gtk::Widget, x: f64, y: f64) {
        let stack = &self.results.stack;
        let Some(anchor) =
            widget.compute_point(stack, &gtk::graphene::Point::new(x as f32, y as f32))
        else {
            return;
        };
        let popup = gtk::Popover::builder()
            .autohide(true)
            .has_arrow(false)
            .build();
        // Der Rahmen der Trefferansicht liefert die Textfarbe auch bei markierten Zeilen.
        popup.set_parent(stack);
        popup.set_pointing_to(Some(&gdk::Rectangle::new(
            anchor.x() as i32,
            anchor.y() as i32,
            1,
            1,
        )));
        let body = column();
        body.set_spacing(2);
        for (action, title) in [
            ("open", tr("Öffnen", "Open")),
            ("open-with", tr("Öffnen mit …", "Open With…")),
            ("preview", tr("Vorschau", "Preview")),
            (
                "reveal",
                tr("Im Dateimanager zeigen", "Show in File Manager"),
            ),
            (
                "reveal-source",
                tr("Äußere Quelldatei zeigen", "Show Outer Source File"),
            ),
            ("copy", tr("Pfad kopieren", "Copy Path")),
            (
                "bookmark",
                tr("Auf Merkliste setzen", "Add to Saved Results"),
            ),
            (
                "remove",
                tr("Aus Trefferliste entfernen", "Remove from Results"),
            ),
            ("trash", tr("In den Papierkorb …", "Move to Trash…")),
        ] {
            let button = gtk::Button::with_label(title);
            button.add_css_class("flat");
            if let Some(label) = button.child().and_downcast::<gtk::Label>() {
                label.set_xalign(0.0);
            }
            let weak = Rc::downgrade(self);
            let popup = popup.clone();
            button.connect_clicked(move |_| {
                popup.popdown();
                if let Some(ui) = weak.upgrade() {
                    if action == "trash" {
                        ui.trash();
                    } else {
                        ui.act(action);
                    }
                }
            });
            body.append(&button);
        }
        let selection = self.selected();
        if let [hit] = selection.as_slice() {
            if let Some(extension) = results::hit_extension(hit) {
                let filter = gtk::Button::with_label(&format!(
                    "{} .{}",
                    tr("Nur Endung", "Only Extension"),
                    display_os_path(&extension)
                ));
                let weak = Rc::downgrade(self);
                let menu = popup.downgrade();
                filter.connect_clicked(move |_| {
                    if let Some(menu) = menu.upgrade() {
                        menu.popdown();
                    }
                    if let Some(ui) = weak.upgrade() {
                        ui.set_context_filter(Some(results::ContextFilter::Extension(
                            extension.clone(),
                        )));
                    }
                });
                body.append(&filter);
            }
            let regular = hit["identity"]["archiveMembers"]
                .as_array()
                .is_none_or(Vec::is_empty);
            if let Some(path) = results::hit_path(hit).filter(|_| regular) {
                let folder = if hit["isDirectory"] == true {
                    Some(path.as_path())
                } else {
                    path.parent()
                };
                if let Some(folder) = folder {
                    for (here, title) in [
                        (true, tr("Hier suchen", "Search Here")),
                        (false, tr("Diesen Ordner ausblenden", "Hide This Folder")),
                    ] {
                        let button = gtk::Button::with_label(title);
                        let folder = folder.to_path_buf();
                        let weak = Rc::downgrade(self);
                        let menu = popup.downgrade();
                        button.connect_clicked(move |_| {
                            if let Some(menu) = menu.upgrade() {
                                menu.popdown();
                            }
                            if let Some(ui) = weak.upgrade() {
                                if here {
                                    let display = display_os_path(folder.as_os_str()).into_owned();
                                    ui.apply_scope_paths(display, vec![folder.clone()]);
                                    ui.start();
                                } else {
                                    ui.set_context_filter(Some(
                                        results::ContextFilter::ExcludeFolder(folder.clone()),
                                    ));
                                }
                            }
                        });
                        body.append(&button);
                    }
                }
            }
        }
        popup.set_child(Some(&body));
        popup.connect_closed(|popup| popup.unparent());
        popup.popup();
    }
}
