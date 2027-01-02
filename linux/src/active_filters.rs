use super::*;

pub(super) const FIELDS: [(&str, (&str, &str)); 10] = [
    ("minw", ("Breite von", "Min Width")),
    ("maxw", ("Breite bis", "Max Width")),
    ("minh", ("Höhe von", "Min Height")),
    ("maxh", ("Höhe bis", "Max Height")),
    ("min-size", ("Größe von", "Min Size")),
    ("max-size", ("Größe bis", "Max Size")),
    (
        "modified-from",
        ("Geändert ab (ISO + Zone)", "Modified From (ISO + Zone)"),
    ),
    (
        "modified-to",
        ("Geändert bis (ISO + Zone)", "Modified To (ISO + Zone)"),
    ),
    (
        "created-from",
        ("Erstellt ab (ISO + Zone)", "Created From (ISO + Zone)"),
    ),
    (
        "created-to",
        ("Erstellt bis (ISO + Zone)", "Created To (ISO + Zone)"),
    ),
];

pub(super) fn is_ocr(name: &str) -> bool {
    matches!(name, "ocr" | "pdf-ocr" | "pptx-ocr")
}

#[derive(Clone, PartialEq, Eq)]
enum Filter {
    Check(&'static str),
    Field(&'static str),
    Calendar(String),
    Line {
        exclude: bool,
        index: usize,
        value: String,
    },
    Criteria,
    Scope,
    Encoding,
    MetadataField,
}

pub(super) struct ActiveFilters {
    widget: gtk::FlowBox,
    pub scroll: gtk::ScrolledWindow,
    entries: RefCell<Vec<(Filter, String)>>,
}

impl ActiveFilters {
    pub fn new() -> Self {
        let widget = gtk::FlowBox::builder()
            .selection_mode(gtk::SelectionMode::None)
            .column_spacing(6)
            .row_spacing(4)
            .min_children_per_line(1)
            .max_children_per_line(16)
            .build();
        widget.update_property(&[gtk::accessible::Property::Label(tr(
            "Aktive Suchfilter",
            "Active Search Filters",
        ))]);
        let scroll = gtk::ScrolledWindow::builder()
            .child(&widget)
            .propagate_natural_height(true)
            .max_content_height(92)
            .hscrollbar_policy(gtk::PolicyType::Never)
            .vscrollbar_policy(gtk::PolicyType::Automatic)
            .visible(false)
            .build();
        Self {
            widget,
            scroll,
            entries: RefCell::new(Vec::new()),
        }
    }
}

impl Ui {
    pub(super) fn update_search_mode(&self) {
        let mode = self.search_mode();
        let fuzzy_enabled = mode == "name"
            && !self
                .checks
                .iter()
                .any(|(key, control)| matches!(*key, "exact" | "regex") && control.is_active());
        for (key, control) in &self.checks {
            if is_ocr(key) {
                control.set_visible(mode == "document");
            }
            if *key == "fuzzy-name" {
                control.set_visible(mode == "name");
                control.set_sensitive(fuzzy_enabled);
            }
        }
        self.metadata_field.set_visible(mode == "metadata");
    }

    fn filter_entries(&self) -> Vec<(Filter, String)> {
        let mut entries = Vec::new();
        if self.only.selected() != 0 {
            entries.push((Filter::Scope, dropdown_filter_text(&self.only)));
        }
        for (key, control) in &self.checks {
            if *key == "archives" {
                if !control.is_active() {
                    entries.push((
                        Filter::Check(key),
                        tr("Ohne Archive", "Without Archives").into(),
                    ));
                }
            } else if control.is_active()
                && control.is_sensitive()
                && (!is_ocr(key) || self.search_mode() == "document")
            {
                entries.push((
                    Filter::Check(key),
                    control.label().unwrap_or_default().into(),
                ));
            }
        }
        if self.search_mode() == "metadata" && self.metadata_field.selected() != 0 {
            entries.push((
                Filter::MetadataField,
                dropdown_filter_text(&self.metadata_field),
            ));
        }
        if self.search_mode() == "content" && self.encoding.selected() != 0 {
            entries.push((Filter::Encoding, dropdown_filter_text(&self.encoding)));
        }
        for ((key, entry), (_, (de, en))) in self.filters.iter().zip(FIELDS) {
            if entry.is_sensitive() && !entry.text().is_empty() {
                entries.push((
                    Filter::Field(key),
                    format!("{} · {}", tr(de, en), entry.text()),
                ));
            }
        }
        for (field, entry) in &self.date_labels {
            if !entry.text().is_empty() {
                let name = if field == "modified" {
                    tr("Geändert", "Modified")
                } else {
                    tr("Erstellt", "Created")
                };
                entries.push((
                    Filter::Calendar(field.clone()),
                    format!("{name} · {}", entry.text()),
                ));
            }
        }
        for (exclude, view, title) in [
            (false, &self.terms, tr("Begriff", "Term")),
            (true, &self.excludes, tr("Ausschluss", "Exclude")),
        ] {
            for (index, value) in lines(view).into_iter().enumerate() {
                let caption = format!("{title} · {value}");
                entries.push((
                    Filter::Line {
                        exclude,
                        index,
                        value,
                    },
                    caption,
                ));
            }
        }
        if self.criteria_enabled.is_active() && self.criteria.borrow().is_some() {
            entries.push((
                Filter::Criteria,
                tr("Zusätzliche Kriterien", "Additional Criteria").into(),
            ));
        }
        entries
    }

    pub(super) fn refresh_active_filters(self: &Rc<Self>) {
        let entries = self.filter_entries();
        if *self.active_filters.entries.borrow() == entries {
            return;
        }
        let count = entries.len();
        let widget = &self.active_filters.widget;
        while let Some(child) = widget.first_child() {
            widget.remove(&child);
        }
        for (filter, title) in &entries {
            let pair = row();
            pair.set_spacing(0);
            pair.add_css_class("linked");
            let edit = gtk::Button::with_label(title);
            if let Some(caption) = edit.child().and_downcast::<gtk::Label>() {
                caption.set_ellipsize(gtk::pango::EllipsizeMode::End);
                caption.set_max_width_chars(24);
            }
            let edit_title = format!("{} {title}", tr("Bearbeiten:", "Edit:"));
            edit.set_tooltip_text(Some(&edit_title));
            let remove = gtk::Button::from_icon_name("window-close-symbolic");
            let remove_title = format!("{} {title}", tr("Entfernen:", "Remove:"));
            remove.set_tooltip_text(Some(&remove_title));
            remove.update_property(&[gtk::accessible::Property::Label(&remove_title)]);
            for (button, clear) in [(&edit, false), (&remove, true)] {
                let ui = Rc::downgrade(self);
                let filter = filter.clone();
                button.connect_clicked(move |_| {
                    if let Some(ui) = ui.upgrade() {
                        ui.use_filter(&filter, clear);
                    }
                });
                pair.append(button);
            }
            widget.append(&pair);
        }
        self.active_filters.scroll.set_visible(count != 0);
        let title = if count == 0 {
            tr("Weitere Suchfilter", "More Search Filters").to_owned()
        } else {
            format!(
                "{} · {count}",
                tr("Weitere Suchfilter", "More Search Filters")
            )
        };
        self.filters_expander.set_label(Some(&title));
        *self.active_filters.entries.borrow_mut() = entries;
    }

    fn use_filter(self: &Rc<Self>, filter: &Filter, clear: bool) {
        let focus = |widget: &gtk::Widget| {
            let mut parent = widget.parent();
            while let Some(ancestor) = parent {
                parent = ancestor.parent();
                if let Ok(expander) = ancestor.downcast::<gtk::Expander>() {
                    expander.set_expanded(true);
                }
            }
            widget.grab_focus();
        };
        match filter {
            Filter::Check(name) => {
                if let Some((_, control)) = self.checks.iter().find(|(key, _)| key == name) {
                    if clear {
                        control.set_active(*name == "archives");
                    } else {
                        focus(control.upcast_ref());
                    }
                }
            }
            Filter::Field(name) => {
                if let Some((_, entry)) = self.filters.iter().find(|(key, _)| key == name) {
                    if clear {
                        entry.set_text("");
                    } else {
                        focus(entry.upcast_ref());
                        entry.select_region(0, -1);
                    }
                }
            }
            Filter::Calendar(field) => {
                if clear {
                    for (_, entry) in self
                        .filters
                        .iter()
                        .filter(|(key, _)| key.starts_with(&format!("{field}-")))
                    {
                        entry.set_text("");
                    }
                    *self.date_values[field].borrow_mut() = None;
                    self.sync_dates();
                    self.search_inputs_changed();
                } else {
                    criteria::date_dialog(&self.date_values[field], &self.date_labels[field]);
                }
            }
            Filter::Line {
                exclude,
                index,
                value,
            } => {
                let view = if *exclude {
                    &self.excludes
                } else {
                    &self.terms
                };
                let buffer = view.buffer();
                let mut start = buffer.start_iter();
                let mut nonempty = 0;
                loop {
                    let mut end = start;
                    if !end.ends_line() {
                        end.forward_to_line_end();
                    }
                    if start != end {
                        if nonempty == *index && buffer.text(&start, &end, false) == *value {
                            if clear {
                                end.forward_char();
                                buffer.delete(&mut start, &mut end);
                            } else {
                                focus(view.upcast_ref());
                                buffer.select_range(&start, &end);
                                view.scroll_to_iter(&mut start, 0.1, false, 0.0, 0.0);
                            }
                            break;
                        }
                        nonempty += 1;
                    }
                    if !start.forward_line() {
                        break;
                    }
                }
            }
            Filter::Criteria => {
                if clear {
                    self.criteria_enabled.set_active(false);
                } else {
                    criteria::open(self);
                }
            }
            Filter::Scope | Filter::Encoding | Filter::MetadataField => {
                let dropdown = match filter {
                    Filter::Scope => &self.only,
                    Filter::Encoding => &self.encoding,
                    _ => &self.metadata_field,
                };
                if clear {
                    dropdown.set_selected(0);
                } else {
                    focus(dropdown.upcast_ref());
                    dropdown.activate();
                }
            }
        }
        self.refresh_active_filters();
    }
}

fn dropdown_filter_text(dropdown: &gtk::DropDown) -> String {
    dropdown
        .selected_item()
        .and_downcast::<gtk::StringObject>()
        .map(|value| value.string().into())
        .unwrap_or_default()
}
