use super::*;

fn state_label(state: &str) -> &str {
    match state {
        "completed" => tr("abgeschlossen", "completed"),
        "warnings" => tr("mit Warnungen abgeschlossen", "completed with warnings"),
        "partial" => tr("unvollständig", "partial"),
        "limited" => tr("Grenze erreicht", "limit reached"),
        "cancelled" => tr("abgebrochen", "cancelled"),
        "failed" => tr("fehlgeschlagen", "failed"),
        _ => state,
    }
}

#[derive(Clone)]
pub(super) enum ContextFilter {
    Extension(std::ffi::OsString),
    ExcludeFolder(PathBuf),
}

impl ContextFilter {
    fn matches(&self, hit: &Value) -> bool {
        match self {
            Self::Extension(expected) => hit_extension(hit).as_ref() == Some(expected),
            Self::ExcludeFolder(folder) => {
                !hit_path(hit).is_some_and(|path| path.starts_with(folder))
            }
        }
    }
}

pub(super) fn hit_path(hit: &Value) -> Option<PathBuf> {
    base64::engine::general_purpose::STANDARD
        .decode(hit["pathBytes"].as_str()?)
        .ok()
        .map(|bytes| PathBuf::from(std::ffi::OsString::from_vec(bytes)))
        .filter(|path| path.is_absolute())
}

pub(super) fn hit_extension(hit: &Value) -> Option<std::ffi::OsString> {
    if hit["isDirectory"] == true {
        return None;
    }
    let identity = favenio_core::hit::HitIdentity::from_value(&hit["identity"])?;
    let path = match identity.archive_members.len().checked_sub(1) {
        Some(index) => identity.archive_member_data(index),
        None => std::borrow::Cow::Borrowed(identity.filesystem_path_data()),
    };
    let name = path.rsplit(|byte| *byte == b'/').next()?;
    let dot = name.iter().rposition(|byte| *byte == b'.')?;
    let extension = name.get(dot + 1..).filter(|bytes| !bytes.is_empty())?;
    if name[..dot].iter().all(|byte| *byte == b'.') {
        return None;
    }
    Some(match std::str::from_utf8(extension) {
        Ok(text) => text.to_lowercase().into(),
        Err(_) => std::ffi::OsString::from_vec(extension.to_ascii_lowercase()),
    })
}

pub(super) fn path_matches(hit: &Value, path: &str, filter: &Option<ContextFilter>) -> bool {
    (path.is_empty()
        || hit["path"]
            .as_str()
            .is_some_and(|value| value.to_lowercase().contains(path)))
        && filter.as_ref().is_none_or(|filter| filter.matches(hit))
}

fn group_row(key: &str, title: &str, count: usize, collapsed: bool) -> glib::BoxedAnyObject {
    let arrow = if collapsed { "▸" } else { "▾" };
    let name = format!("{arrow} {title} ({count})");
    glib::BoxedAnyObject::new(
        json!({"kind":"group", "key":key, "title":title, "count":count, "name":name}),
    )
}

pub(super) struct ResultView {
    pub store: gio::ListStore,
    pub selection: gtk::MultiSelection,
    pub table: gtk::ColumnView,
    pub table_factories: Vec<gtk::SignalListItemFactory>,
    pub column_layout: column_layout::ColumnLayout,
    pub grid: gtk::GridView,
    pub two_line: gtk::ListView,
    pub two_line_factory: gtk::SignalListItemFactory,
    pub grid_factory: gtk::SignalListItemFactory,
    pub stack: gtk::Stack,
    pub path_filter: gtk::SearchEntry,
    pub context_filter: RefCell<Option<ContextFilter>>,
    pub context_filter_button: gtk::Button,
    pub grouping: gtk::DropDown,
    pub sorting: gtk::DropDown,
    pub ascending: gtk::CheckButton,
    changing_sort: std::cell::Cell<bool>,
    pub group_controls: gtk::Box,
    pub collapse: gtk::Button,
    pub expand: gtk::Button,
    pub view_mode: gtk::DropDown,
}

impl ResultView {
    pub fn new(quick: bool) -> Self {
        let store = gio::ListStore::new::<glib::BoxedAnyObject>();
        let selection = gtk::MultiSelection::new(Some(store.clone()));
        let table = gtk::ColumnView::new(Some(selection.clone()));
        table.set_hexpand(true);
        table.set_vexpand(true);
        table.add_css_class("data-table");
        table.set_reorderable(true);
        let mut table_factories = Vec::new();
        for &(key, (de, en), width) in column_layout::COLUMNS {
            let title = tr(de, en);
            let factory = gtk::SignalListItemFactory::new();
            factory.connect_setup(|_, item| {
                let item = item.downcast_ref::<gtk::ListItem>().unwrap();
                let l = label("");
                l.set_ellipsize(gtk::pango::EllipsizeMode::End);
                item.set_child(Some(&l));
            });
            factory.connect_bind(move |_, item| {
                let item = item.downcast_ref::<gtk::ListItem>().unwrap();
                let object = item.item().and_downcast::<glib::BoxedAnyObject>().unwrap();
                let value = object.borrow::<Value>();
                let l = item.child().and_downcast::<gtk::Label>().unwrap();
                let cell = if ["modified", "created"].contains(&key) && value[key].is_number() {
                    value[key]
                        .as_f64()
                        .and_then(|v| glib::DateTime::from_unix_local(v.floor() as i64).ok())
                        .and_then(|v| v.format("%x %H:%M").ok())
                        .map(|s| s.to_string())
                        .unwrap_or_default()
                } else if key == "size" && value[key].is_number() {
                    glib::format_size(value[key].as_u64().unwrap_or(0)).to_string()
                } else if let Some(s) = value[key].as_str() {
                    s.to_owned()
                } else if value[key].is_number() {
                    value[key].to_string()
                } else {
                    String::new()
                };
                l.set_text(&cell);
                l.set_tooltip_text(Some(value["path"].as_str().unwrap_or("")));
            });
            table_factories.push(factory.clone());
            let c = gtk::ColumnViewColumn::new(Some(title), Some(factory));
            c.set_id(Some(key));
            if key != "location" {
                c.set_sorter(Some(&gtk::CustomSorter::new(|_, _| gtk::Ordering::Equal)));
            }
            c.set_resizable(true);
            c.set_expand(key == "folder");
            c.set_fixed_width(width);
            table.append_column(&c);
        }
        let column_layout = column_layout::ColumnLayout::new(&table, quick);
        let grouping = gtk::DropDown::from_strings(&[
            tr("Keine Gruppierung", "No Grouping"),
            tr("Nach Ordner", "By Folder"),
            tr("Nach Endung", "By Extension"),
            tr("Nach Quellarchiv", "By Source Archive"),
        ]);
        let sorting = gtk::DropDown::from_strings(&[
            tr("Name", "Name"),
            tr("Größe", "Size"),
            tr("Pfad", "Path"),
            tr("Typ", "Type"),
            tr("Geändert", "Modified"),
            tr("Erstellt", "Created"),
            tr("Bildmaße", "Dimensions"),
            tr("Finder-Tags", "Finder Tags"),
            tr("Finder-Kommentar", "Finder Comment"),
            tr("Eingangsreihenfolge", "Arrival Order"),
        ]);
        let path_filter = gtk::SearchEntry::builder()
            .placeholder_text(tr("Trefferpfad filtern", "Filter Result Paths"))
            .search_delay(120)
            .hexpand(true)
            .build();
        path_filter.update_property(&[gtk::accessible::Property::Label(tr(
            "Trefferpfad filtern",
            "Filter Result Paths",
        ))]);
        path_filter.set_tooltip_text(Some(tr(
            "Filtert die aktuelle Trefferliste nach ihrem Pfad",
            "Filters the current results by path",
        )));
        let context_filter_button = gtk::Button::new();
        context_filter_button.set_visible(false);
        let ascending = gtk::CheckButton::with_label(tr("Aufsteigend", "Ascending"));
        ascending.set_active(true);
        let group_controls = if quick { column() } else { row() };
        group_controls.append(&grouping);
        group_controls.append(&sorting);
        group_controls.append(&ascending);
        let collapse = gtk::Button::with_label(tr("Alle einklappen", "Collapse All"));
        let expand = gtk::Button::with_label(tr("Alle ausklappen", "Expand All"));
        collapse.set_visible(false);
        expand.set_visible(false);
        group_controls.append(&collapse);
        group_controls.append(&expand);
        let view_mode = gtk::DropDown::from_strings(&[
            tr("Liste", "List"),
            tr("Miniaturen", "Thumbnails"),
            tr("Zweizeilige Liste", "Two-Line List"),
        ]);
        view_mode.update_property(&[gtk::accessible::Property::Label(tr(
            "Trefferansicht wechseln",
            "Change Result View",
        ))]);
        group_controls.append(&view_mode);
        group_controls.append(&column_layout.menu);
        let grid_factory = gtk::SignalListItemFactory::new();
        grid_factory.connect_setup(|_, item| {
            let i = item.downcast_ref::<gtk::ListItem>().unwrap();
            let b = column();
            let icon = gtk::Image::from_icon_name("text-x-generic-symbolic");
            icon.set_pixel_size(64);
            b.append(&icon);
            let l = label("");
            l.set_wrap(true);
            l.set_max_width_chars(22);
            b.append(&l);
            b.set_size_request(160, 110);
            i.set_child(Some(&b));
        });
        grid_factory.connect_bind(|_, item| {
            let i = item.downcast_ref::<gtk::ListItem>().unwrap();
            let o = i.item().and_downcast::<glib::BoxedAnyObject>().unwrap();
            let v = o.borrow::<Value>();
            let b = i.child().and_downcast::<gtk::Box>().unwrap();
            let icon = b.first_child().and_downcast::<gtk::Image>().unwrap();
            icon.set_icon_name(Some(if v["isDirectory"] == true {
                "folder-symbolic"
            } else {
                "text-x-generic-symbolic"
            }));
            let l = b.last_child().and_downcast::<gtk::Label>().unwrap();
            l.set_text(v["name"].as_str().or(v["title"].as_str()).unwrap_or(""));
            b.set_tooltip_text(v["path"].as_str());
        });
        let grid = gtk::GridView::new(Some(selection.clone()), Some(grid_factory.clone()));
        grid.set_min_columns(1);
        grid.set_max_columns(12);
        let two_line_factory = gtk::SignalListItemFactory::new();
        two_line_factory.connect_setup(|_, item| {
            let item = item.downcast_ref::<gtk::ListItem>().unwrap();
            let body = column();
            body.set_spacing(2);
            body.set_margin_start(8);
            body.set_margin_end(8);
            body.set_margin_top(4);
            body.set_margin_bottom(4);
            let name = label("");
            name.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
            let location = label("");
            location.set_ellipsize(gtk::pango::EllipsizeMode::End);
            location.add_css_class("dim-label");
            body.append(&name);
            body.append(&location);
            item.set_child(Some(&body));
        });
        two_line_factory.connect_bind(|_, item| {
            let item = item.downcast_ref::<gtk::ListItem>().unwrap();
            let value = item.item().and_downcast::<glib::BoxedAnyObject>().unwrap();
            let hit = value.borrow::<Value>();
            let body = item.child().and_downcast::<gtk::Box>().unwrap();
            let name = body.first_child().and_downcast::<gtk::Label>().unwrap();
            let location = body.last_child().and_downcast::<gtk::Label>().unwrap();
            name.set_text(hit["name"].as_str().unwrap_or(""));
            let details = ["folder", "location"]
                .iter()
                .filter_map(|key| hit[*key].as_str().filter(|item| !item.is_empty()))
                .collect::<Vec<_>>()
                .join(" · ");
            location.set_text(&details);
            location.set_visible(!details.is_empty());
            body.set_tooltip_text(hit["path"].as_str());
        });
        let two_line = gtk::ListView::new(Some(selection.clone()), Some(two_line_factory.clone()));
        two_line.add_css_class("data-table");
        let result_stack = gtk::Stack::new();
        result_stack.add_named(
            &gtk::ScrolledWindow::builder()
                .child(&table)
                .vexpand(true)
                .min_content_height(180)
                .build(),
            Some("list"),
        );
        result_stack.add_named(
            &gtk::ScrolledWindow::builder()
                .child(&grid)
                .vexpand(true)
                .build(),
            Some("grid"),
        );
        result_stack.add_named(
            &gtk::ScrolledWindow::builder()
                .child(&two_line)
                .vexpand(true)
                .build(),
            Some("two-line"),
        );
        result_stack.set_vexpand(true);
        Self {
            store,
            selection,
            table,
            table_factories,
            column_layout,
            grid,
            grid_factory,
            two_line,
            two_line_factory,
            stack: result_stack,
            path_filter,
            context_filter: RefCell::new(None),
            context_filter_button,
            grouping,
            sorting,
            ascending,
            changing_sort: std::cell::Cell::new(false),
            group_controls,
            collapse,
            expand,
            view_mode,
        }
    }

    fn update_sort_indicator(&self, key: &str) {
        let column_id = match key {
            "path" => "folder",
            "dims" => "dimensions",
            _ => key,
        };
        let columns = self.table.columns();
        let column = (0..columns.n_items())
            .filter_map(|index| columns.item(index).and_downcast::<gtk::ColumnViewColumn>())
            .find(|column| column.id().as_deref() == Some(column_id));
        let direction = if self.ascending.is_active() {
            gtk::SortType::Ascending
        } else {
            gtk::SortType::Descending
        };
        self.changing_sort.set(true);
        self.table.sort_by_column(column.as_ref(), direction);
        self.changing_sort.set(false);
    }
}

pub(super) fn connect_controls(ui: &Rc<Ui>) {
    ui.results.update_sort_indicator(ui.sort_key());
    let weak = Rc::downgrade(ui);
    ui.results.path_filter.connect_search_changed(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.refresh_projection();
        }
    });
    let weak = Rc::downgrade(ui);
    ui.results.context_filter_button.connect_clicked(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.set_context_filter(None);
        }
    });
    if let Some(sorter) = ui
        .results
        .table
        .sorter()
        .and_downcast::<gtk::ColumnViewSorter>()
    {
        let weak = Rc::downgrade(ui);
        sorter.connect_changed(move |sorter, _| {
            let Some(ui) = weak.upgrade().filter(|ui| !ui.results.changing_sort.get()) else {
                return;
            };
            let key = sorter.primary_sort_column().and_then(|column| {
                column.id().map(|id| match id.as_str() {
                    "folder" => "path".into(),
                    "dimensions" => "dims".into(),
                    _ => id,
                })
            });
            let Some(index) = key
                .and_then(|key| SORT_KEYS.iter().position(|name| *name == key))
                .map(|index| index as u32)
            else {
                return;
            };
            let ascending = sorter.primary_sort_order() == gtk::SortType::Ascending;
            if ui.results.sorting.selected() == index
                && ui.results.ascending.is_active() == ascending
            {
                return;
            }
            ui.results.changing_sort.set(true);
            ui.results.sorting.set_selected(index);
            ui.results.ascending.set_active(ascending);
            ui.results.changing_sort.set(false);
            ui.results
                .ascending
                .set_sensitive(ui.sort_key() != "arrival");
            ui.refresh_projection();
        });
    }
    let weak = Rc::downgrade(ui);
    ui.results
        .grouping
        .connect_selected_notify(move |grouping| {
            if let Some(ui) = weak.upgrade() {
                let grouped = grouping.selected() != 0;
                ui.results.collapse.set_visible(grouped);
                ui.results.expand.set_visible(grouped);
                ui.collapsed.borrow_mut().clear();
                ui.refresh_projection();
            }
        });
    let weak = Rc::downgrade(ui);
    ui.results.sorting.connect_selected_notify(move |_| {
        if let Some(ui) = weak.upgrade().filter(|ui| !ui.results.changing_sort.get()) {
            ui.results
                .ascending
                .set_sensitive(ui.sort_key() != "arrival");
            ui.results.update_sort_indicator(ui.sort_key());
            ui.refresh_projection();
        }
    });
    let weak = Rc::downgrade(ui);
    ui.results.ascending.connect_toggled(move |_| {
        if let Some(ui) = weak.upgrade().filter(|ui| !ui.results.changing_sort.get()) {
            ui.results.update_sort_indicator(ui.sort_key());
            ui.refresh_projection();
        }
    });
    let weak = Rc::downgrade(ui);
    ui.results.collapse.connect_clicked(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.collapse_all();
        }
    });
    let weak = Rc::downgrade(ui);
    ui.results.expand.connect_clicked(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.collapsed.borrow_mut().clear();
            ui.refresh_projection();
        }
    });
    let weak = Rc::downgrade(ui);
    ui.results.view_mode.connect_selected_notify(move |v| {
        if let Some(ui) = weak.upgrade() {
            let mode = v.selected();
            ui.results.column_layout.menu.set_visible(mode == 0);
            ui.results.stack.set_visible_child_name(
                ["list", "grid", "two-line"]
                    .get(mode as usize)
                    .copied()
                    .unwrap_or("list"),
            );
        }
    });
    let weak = Rc::downgrade(ui);
    ui.results.grid.connect_activate(move |_, position| {
        if let Some(ui) = weak.upgrade() {
            ui.activate_row(position);
        }
    });
    let weak = Rc::downgrade(ui);
    ui.results.two_line.connect_activate(move |_, position| {
        if let Some(ui) = weak.upgrade() {
            ui.activate_row(position);
        }
    });
}

impl Ui {
    pub(super) fn result_layout_mode(&self) -> &'static str {
        let mode = self.search_mode();
        if mode == "name"
            && self.filters.iter().any(|(key, entry)| {
                ["minw", "maxw", "minh", "maxh"].contains(key) && !entry.text().trim().is_empty()
            })
        {
            "image"
        } else {
            mode
        }
    }

    pub(super) fn configuration(&self) -> Configuration {
        let mut configuration = Configuration {
            pattern: self.query.text().to_string(),
            roots: lines(&self.roots),
            options: self.options(),
            root_bytes: None,
            continuation: self
                .retained_options
                .borrow()
                .iter()
                .find(|option| option["name"] == "__continuation")
                .map(|proof| proof["value"].clone()),
        };
        if let Some((display, paths)) = self.root_identity.borrow().as_ref() {
            if text(&self.roots) == *display {
                use std::os::unix::ffi::OsStrExt;
                configuration.roots = paths
                    .iter()
                    .map(|path| favenio_core::hit::display_os_path(path.as_os_str()).into_owned())
                    .collect();
                configuration.root_bytes = Some(
                    paths
                        .iter()
                        .map(|path| {
                            base64::engine::general_purpose::STANDARD
                                .encode(path.as_os_str().as_bytes())
                        })
                        .collect(),
                );
            }
        }
        configuration
    }
    pub(super) fn apply_configuration(&self, value: &Value) {
        let suppressed = self.suppress_quick.replace(true);
        self.query.set_text(value["pattern"].as_str().unwrap_or(""));
        let replace_roots = value["roots"]
            .as_array()
            .is_some_and(|values| !values.is_empty());
        if replace_roots {
            self.root_confirmed.set(true);
            self.roots
                .buffer()
                .set_text(&strings(&value["roots"]).join("\n"));
        }
        let options = value["options"].as_array().cloned().unwrap_or_default();
        *self.retained_options.borrow_mut() = options.clone();
        if let Some(proof) = value.get("continuation") {
            self.retained_options
                .borrow_mut()
                .push(json!({"name":"__continuation","value":proof}));
        }
        let get = |name: &str| {
            options
                .iter()
                .find(|v| v["name"] == name)
                .and_then(|v| v["value"].as_str())
                .unwrap_or("")
        };
        self.mode.set_selected(
            SEARCH_MODES
                .iter()
                .position(|s| *s == get("mode"))
                .unwrap_or(0) as u32,
        );
        self.only.set_selected(
            SEARCH_SCOPES
                .iter()
                .position(|s| *s == get("only"))
                .unwrap_or(0) as u32,
        );
        for (key, control) in &self.checks {
            control.set_active(get(key) == "1");
        }
        for (key, control) in &self.filters {
            control.set_text(get(key));
        }
        self.encoding.set_selected(
            self.encodings
                .iter()
                .position(|s| s == get("encoding"))
                .unwrap_or(0) as u32,
        );
        self.metadata_field.set_selected(
            self.metadata_fields
                .iter()
                .position(|field| field == get("field"))
                .map(|index| index as u32 + 1)
                .unwrap_or(0),
        );
        self.terms.buffer().set_text(
            &options
                .iter()
                .filter(|v| v["name"] == "term")
                .filter_map(|v| v["value"].as_str())
                .collect::<Vec<_>>()
                .join("\n"),
        );
        self.excludes.buffer().set_text(
            &options
                .iter()
                .filter(|v| v["name"] == "exclude")
                .filter_map(|v| v["value"].as_str())
                .collect::<Vec<_>>()
                .join("\n"),
        );
        let dates = serde_json::from_str::<Value>(get("date-ranges")).unwrap_or(Value::Null);
        for (field, value) in &self.date_values {
            *value.borrow_mut() = dates["ranges"].get(field).cloned();
        }
        self.sync_dates();
        *self.criteria.borrow_mut() = serde_json::from_str(get("criteria")).ok();
        self.criteria_enabled
            .set_active(self.criteria.borrow().is_some());
        if replace_roots {
            *self.root_identity.borrow_mut() = value["rootBytes"]
                .as_array()
                .and_then(|values| {
                    values
                        .iter()
                        .map(|v| {
                            base64::engine::general_purpose::STANDARD
                                .decode(v.as_str()?)
                                .ok()
                                .map(|b| PathBuf::from(std::ffi::OsString::from_vec(b)))
                        })
                        .collect::<Option<Vec<_>>>()
                })
                .map(|paths| (text(&self.roots), paths));
        }
        self.refresh_scope_caption();
        self.suppress_quick.set(suppressed);
        self.inputs_dirty.set(true);
    }
    pub(super) fn install_recording(&self, mut value: Value) {
        self.reset_search_state();
        self.apply_configuration(&value["configuration"]);
        self.results.column_layout.apply(self.result_layout_mode());
        let mut snapshot = self.configuration();
        snapshot.continuation = None;
        *self.last_configuration.borrow_mut() = Some(snapshot);
        *self.all_hits.borrow_mut() = match value.get_mut("hits").map(Value::take) {
            Some(Value::Array(hits)) => hits.into_iter().map(glib::BoxedAnyObject::new).collect(),
            _ => Vec::new(),
        };
        *self.run.borrow_mut() = value["runID"].as_str().map(str::to_owned);
        self.ended.set(true);
        *self.run_state.borrow_mut() = "recorded".into();
        self.warning_count
            .set(value["warningCount"].as_u64().unwrap_or(0));
        self.results.selection.unselect_all();
        *self.initial_selection.borrow_mut() = value["selection"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|index| index.as_u64())
            .filter_map(|index| {
                self.all_hits
                    .borrow()
                    .get(index as usize)
                    .and_then(|hit| hit.borrow::<Value>()["id"].as_str().map(str::to_owned))
            })
            .collect();
        self.refresh_projection();
        let state = state_label(value["state"].as_str().unwrap_or(""));
        let warnings = self.warning_count.get();
        self.status.set_text(&if is_german() {
            format!(
                "Aufgezeichneter Stand · {state} · {warnings} Warnungen · keine neue Suche ausgeführt"
            )
        } else {
            format!(
                "Recorded state · {state} · {warnings} warnings · no new search executed"
            )
        });
    }
    pub(super) fn set_context_filter(&self, filter: Option<ContextFilter>) {
        let caption = filter.as_ref().map(|filter| match filter {
            ContextFilter::Extension(extension) => format!(".{} ×", display_os_path(extension)),
            ContextFilter::ExcludeFolder(folder) => {
                let name = folder.file_name().unwrap_or(folder.as_os_str());
                format!("{} {} ×", tr("Ohne", "Without"), display_os_path(name))
            }
        });
        self.results
            .context_filter_button
            .set_visible(caption.is_some());
        if let Some(caption) = caption {
            self.results.context_filter_button.set_label(&caption);
            if let Some(label) = self
                .results
                .context_filter_button
                .child()
                .and_downcast::<gtk::Label>()
            {
                label.set_max_width_chars(17);
                label.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
            }
            let title = format!(
                "{} {caption}",
                tr("Kontextfilter entfernen:", "Remove Context Filter:")
            );
            self.results
                .context_filter_button
                .set_tooltip_text(Some(&title));
        }
        *self.results.context_filter.borrow_mut() = filter;
        self.refresh_projection();
    }

    pub(super) fn has_path_filter(&self) -> bool {
        !self.results.path_filter.text().is_empty()
            || self.results.context_filter.borrow().is_some()
    }

    pub(super) fn path_filter_text(&self) -> String {
        self.results.path_filter.text().to_lowercase()
    }

    fn projection(
        &self,
        collapse_all: bool,
        path_filter: bool,
    ) -> Result<model_search::Projection, String> {
        let mode = ["none", "folder", "fileExtension", "archive"]
            .get(self.results.grouping.selected() as usize)
            .copied()
            .unwrap_or("none");
        let collapsed = self.collapsed.borrow();
        self.model.projection(
            self.result_order(&self.run.borrow()),
            mode,
            if path_filter {
                Vec::new()
            } else {
                collapsed.iter().map(String::as_str).collect()
            },
            collapse_all,
        )
    }
    pub(super) fn refresh_streaming_results(&self) {
        if !self.arrival_prefix.get()
            || self.results.grouping.selected() != 0
            || self.sort_key() != "arrival"
            || !self.initial_selection.borrow().is_empty()
            || self.has_path_filter()
        {
            self.refresh_projection();
            return;
        }
        let source = self.all_hits.borrow();
        let start = self.results.store.n_items();
        let rows = source[start as usize..].to_vec();
        drop(source);
        if rows.is_empty() {
            return;
        }
        // Die bisherigen GTK-Objekte bleiben stehen und behalten ihre Auswahl.
        self.results.store.splice(start, 0, &rows);
    }
    pub(super) fn refresh_projection(&self) {
        let mut selected: std::collections::HashSet<_> = self
            .selected_rows()
            .iter()
            .filter_map(|hit| hit.borrow::<Value>()["id"].as_str().map(str::to_owned))
            .collect();
        selected.extend(self.initial_selection.borrow().iter().cloned());
        let path = self.path_filter_text();
        let context = self.results.context_filter.borrow().clone();
        let filtered = !path.is_empty() || context.is_some();
        let Ok(value) = self.projection(false, filtered) else {
            return;
        };
        self.arrival_prefix.set(value.arrival_prefix && !filtered);
        let source = self.all_hits.borrow();
        let collapsed = self.collapsed.borrow();
        let mut objects = Vec::with_capacity(value.rows.len());
        let mut rows = value.rows.into_iter();
        while let Some(row) = rows.next() {
            match row {
                model_search::ProjectionRow::Group { key, title, count } => {
                    let is_collapsed = collapsed.contains(&key);
                    if filtered {
                        // Der Kern liefert bei gesetztem Pfadfilter alle Mitglieder
                        // der Gruppe. Treffer und Summen bleiben auch eingeklappt korrekt.
                        let matches: Vec<_> = rows
                            .by_ref()
                            .take(count)
                            .filter_map(|row| match row {
                                model_search::ProjectionRow::Hit { index } => source
                                    .get(index)
                                    .filter(|hit| {
                                        path_matches(&hit.borrow::<Value>(), &path, &context)
                                    })
                                    .cloned(),
                                _ => None,
                            })
                            .collect();
                        if !matches.is_empty() {
                            objects.push(group_row(&key, &title, matches.len(), is_collapsed));
                            if !is_collapsed {
                                objects.extend(matches);
                            }
                        }
                    } else {
                        objects.push(group_row(&key, &title, count, is_collapsed));
                    }
                }
                model_search::ProjectionRow::Hit { index } => {
                    if let Some(hit) = source
                        .get(index)
                        .filter(|hit| path_matches(&hit.borrow::<Value>(), &path, &context))
                    {
                        objects.push(hit.clone());
                    }
                }
            }
        }
        drop(collapsed);
        drop(source);
        let store = &self.results.store;
        let old_count = store.n_items() as usize;
        let new_count = objects.len();
        let smaller = old_count.min(new_count);
        let same = |old: usize, new: usize| {
            store
                .item(old as u32)
                .and_downcast::<glib::BoxedAnyObject>()
                .is_some_and(|row| {
                    row == objects[new] || {
                        let before = row.borrow::<Value>();
                        let after = objects[new].borrow::<Value>();
                        before["kind"] == "group"
                            && after["kind"] == "group"
                            && before["key"] == after["key"]
                            && before["name"] == after["name"]
                    }
                })
        };
        let unchanged_start = (0..smaller).take_while(|i| same(*i, *i)).count();
        let unchanged_end = (0..smaller - unchanged_start)
            .take_while(|i| same(old_count - 1 - i, new_count - 1 - i))
            .count();
        if unchanged_start == old_count
            && old_count == new_count
            && self.initial_selection.borrow().is_empty()
        {
            return;
        }
        self.rebuilding.set(true);
        if old_count != new_count || unchanged_start != new_count {
            store.splice(
                unchanged_start as u32,
                (old_count - unchanged_start - unchanged_end) as u32,
                &objects[unchanged_start..new_count - unchanged_end],
            );
        }
        if !selected.is_empty() {
            for (i, item) in objects.iter().enumerate() {
                let hit = item.borrow::<Value>();
                if let Some(id) = hit["id"].as_str().filter(|id| selected.contains(*id)) {
                    if !self.results.selection.is_selected(i as u32) {
                        self.results.selection.select_item(i as u32, false);
                    }
                    self.initial_selection.borrow_mut().remove(id);
                }
            }
        }
        self.rebuilding.set(false);
        self.update_preview();
        if self.selected_rows().is_empty() && self.preview_docked_id.borrow().is_some() {
            self.dismiss_docked_preview();
        }
    }
    pub(super) fn collapse_all(&self) {
        if let Ok(value) = self.projection(true, false) {
            let mut collapsed = self.collapsed.borrow_mut();
            for row in value.rows {
                if let model_search::ProjectionRow::Group { key, .. } = row {
                    collapsed.insert(key);
                }
            }
        }
        self.refresh_projection();
    }
    pub(super) fn activate_row(self: &Rc<Self>, position: u32) {
        let Some(item) = self
            .results
            .store
            .item(position)
            .and_downcast::<glib::BoxedAnyObject>()
        else {
            return;
        };
        let value = item.borrow::<Value>();
        if let Some(key) = value["key"].as_str() {
            let mut c = self.collapsed.borrow_mut();
            if !c.remove(key) {
                c.insert(key.to_owned());
            }
            drop(c);
            self.refresh_projection();
        } else {
            self.results.selection.select_item(position, true);
            self.act("open");
        }
    }
    pub(super) fn show_duplicates(&self, event: &Value) {
        let indices = event["indices"].as_array().map_or(&[][..], Vec::as_slice);
        let hits = self.all_hits.borrow();
        Self::show_duplicate_report(&self.window, &event["result"], |index| {
            let hit = hits
                .get(indices.get(index)?.as_u64()? as usize)?
                .borrow::<Value>();
            let archived = hit["identity"]["archiveMembers"]
                .as_array()
                .is_some_and(|members| !members.is_empty());
            Some((hit["path"].as_str()?.to_owned(), archived))
        });
    }

    pub(super) fn show_duplicate_report(
        parent: &impl IsA<gtk::Window>,
        result: &Value,
        member: impl Fn(usize) -> Option<(String, bool)>,
    ) {
        let mut output = if is_german() {
            format!(
                "Zustand: {} · {} Dateien geprüft · {} Bytes gelesen\nDie Übereinstimmung wurde byteweise bestätigt. Hardlinks zählen nicht als zusätzlicher Speicher.\n\n",
                state_label(result["state"].as_str().unwrap_or("")),
                result["hashedFiles"],
                result["readBytes"]
            )
        } else {
            format!(
                "State: {} · {} files checked · {} bytes read\nMatches were confirmed byte-for-byte. Hard links are not counted as additional storage.\n\n",
                state_label(result["state"].as_str().unwrap_or("")),
                result["hashedFiles"],
                result["readBytes"]
            )
        };
        let groups = result["groups"].as_array().map_or(&[][..], Vec::as_slice);
        let mut logical_bytes = 0u64;
        let mut archive_groups = 0usize;
        for (group_number, group) in groups.iter().enumerate() {
            let members = group["memberIDs"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|id| id.as_str()?.parse::<usize>().ok().and_then(&member))
                .collect::<Vec<_>>();
            let archived = members.iter().filter(|(_, archived)| *archived).count();
            let size = group["size"].as_u64().unwrap_or(0);
            let physical = group["physicalFiles"].as_u64().unwrap_or(0);
            if archived == 0 {
                logical_bytes =
                    logical_bytes.saturating_add(size.saturating_mul(physical.saturating_sub(1)));
            } else {
                archive_groups += 1;
            }
            output.push_str(&format!(
                "{} {} · {} · {}
",
                tr("Gruppe", "Group"),
                group_number + 1,
                glib::format_size(size),
                if archived == 0 {
                    format!("{physical} {}", tr("physische Dateien", "physical files"))
                } else {
                    format!(
                        "{} {} · {archived} {}",
                        members.len(),
                        tr("Treffer", "results"),
                        tr("Archivmitglieder", "archive members")
                    )
                }
            ));
            for (path, _) in members {
                output.push_str(&path);
                output.push('\n');
            }
            output.push('\n');
        }
        let summary = format!(
            "{} {} · {} {} · {} {}\n\n",
            groups.len(),
            tr("Dubletten-Gruppen", "duplicate groups"),
            archive_groups,
            tr(
                "Gruppen mit Archivmitgliedern",
                "groups with archive members"
            ),
            glib::format_size(logical_bytes),
            tr(
                "zusätzliche logische Dateigröße außerhalb von Archivgruppen",
                "extra logical file size outside archive groups"
            ),
        );
        output.insert_str(0, &summary);
        for issue in result["issues"].as_array().into_iter().flatten() {
            output.push_str(
                issue["message"]
                    .as_str()
                    .unwrap_or(tr("Nicht geprüft", "Not checked")),
            );
            output.push('\n');
        }
        Self::text_window_for(parent, tr("Dublettenprüfung", "Duplicate Check"), &output);
    }
    fn text_window_for(parent: &impl IsA<gtk::Window>, title: &str, content: &str) {
        let window = gtk::Window::builder()
            .title(title)
            .transient_for(parent)
            .modal(parent.upcast_ref::<gtk::Window>().is_modal())
            .default_width(760)
            .default_height(550)
            .build();
        let view = gtk::TextView::builder()
            .editable(false)
            .monospace(true)
            .wrap_mode(gtk::WrapMode::WordChar)
            .build();
        view.buffer().set_text(content);
        let body = column();
        body.append(
            &gtk::ScrolledWindow::builder()
                .child(&view)
                .vexpand(true)
                .build(),
        );
        let close = gtk::Button::with_label(tr("Schließen", "Close"));
        close.set_halign(gtk::Align::End);
        let weak = window.downgrade();
        close.connect_clicked(move |_| {
            if let Some(window) = weak.upgrade() {
                window.close();
            }
        });
        body.append(&close);
        window.set_child(Some(&body));
        window.present();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_extension_uses_original_file_and_archive_bytes() {
        let file = |name: &[u8]| {
            let path = display_os_path(&std::ffi::OsString::from_vec(name.to_vec())).into_owned();
            json!({"identity": {"filesystemPath": path, "archiveMembers": [], "archiveMemberBytes": [],
                               "filesystemPathBytes": base64::engine::general_purpose::STANDARD.encode(name)}})
        };
        let mixed = ContextFilter::Extension(hit_extension(&file(b"/a.\xffTXT")).unwrap());
        assert!(mixed.matches(&file(b"/b.\xfftxt")));
        assert!(!mixed.matches(&file(b"/b.\xfetxt")));
        let first = file(b"/a.\xff");
        let second = file(b"/b.\xfe");
        let filter = ContextFilter::Extension(hit_extension(&first).unwrap());
        assert!(filter.matches(&first));
        assert!(!filter.matches(&second));
        let mut archive = file(b"/example.tar");
        archive["identity"]["archiveMembers"] = json!(["nested/a.�"]);
        archive["identity"]["archiveMemberBytes"] =
            json!([base64::engine::general_purpose::STANDARD.encode(b"nested/a.\xff")]);
        assert!(filter.matches(&archive));
        assert_eq!(hit_extension(&file(b"/book.PDF")), Some("pdf".into()));
        assert!(hit_extension(&file(b"/..gitignore")).is_none());
    }
}
