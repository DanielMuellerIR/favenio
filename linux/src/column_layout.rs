use super::*;
use std::collections::BTreeMap;

pub(super) const COLUMNS: &[(&str, (&str, &str), i32)] = &[
    ("name", ("Name", "Name"), 230),
    ("location", ("Fundstelle", "Match"), 210),
    ("folder", ("Pfad", "Path"), 310),
    ("size", ("Größe", "Size"), 85),
    ("type", ("Typ", "Type"), 115),
    ("modified", ("Änderungsdatum", "Modified"), 150),
    ("created", ("Erstellungsdatum", "Created"), 150),
    ("dimensions", ("Maße", "Dimensions"), 115),
    ("finderTags", ("Finder-Tags", "Finder Tags"), 180),
    ("finderComment", ("Finder-Kommentar", "Finder Comment"), 220),
];

#[derive(Clone, Debug, Eq, PartialEq, serde::Serialize, serde::Deserialize)]
struct Column {
    key: String,
    width: i32,
    visible: bool,
}

type Layouts = BTreeMap<String, Vec<Column>>;

pub(super) struct ColumnLayout {
    table: gtk::ColumnView,
    quick: bool,
    mode: std::cell::Cell<Option<&'static str>>,
    path: PathBuf,
    saved: RefCell<Layouts>,
    current: RefCell<Layouts>,
    pub menu: gtk::MenuButton,
    choices: gtk::Box,
}

impl ColumnLayout {
    pub fn new(table: &gtk::ColumnView, quick: bool) -> Self {
        let path = glib::user_config_dir().join("favenio").join(if quick {
            "quick-columns.json"
        } else {
            "main-columns.json"
        });
        let saved = read_layouts(&path);
        let choices = column();
        choices.set_spacing(4);
        let popover = gtk::Popover::new();
        popover.set_child(Some(&choices));
        let menu = gtk::MenuButton::builder()
            .label(tr("Spalten", "Columns"))
            .popover(&popover)
            .build();
        let layout = Self {
            table: table.clone(),
            quick,
            mode: std::cell::Cell::new(None),
            path,
            current: RefCell::new(saved.clone()),
            saved: RefCell::new(saved),
            menu,
            choices,
        };
        layout.apply("name");
        layout
    }

    fn columns(&self) -> Vec<gtk::ColumnViewColumn> {
        self.table
            .columns()
            .iter::<gtk::ColumnViewColumn>()
            .filter_map(Result::ok)
            .collect()
    }

    fn capture(&self) {
        let Some(mode) = self.mode.get() else { return };
        let columns: Vec<_> = self
            .columns()
            .iter()
            .filter_map(|column| {
                Some(Column {
                    key: column.id()?.into(),
                    width: column.fixed_width(),
                    visible: column.is_visible(),
                })
            })
            .collect();
        if columns == defaults(mode, self.quick) {
            self.current.borrow_mut().remove(mode);
        } else {
            self.current.borrow_mut().insert(mode.to_owned(), columns);
        }
    }

    pub fn apply(&self, mode: &'static str) {
        if self.mode.get() == Some(mode) {
            return;
        }
        self.capture();
        self.mode.set(Some(mode));
        let defaults = defaults(mode, self.quick);
        let current = self.current.borrow();
        let preferred = current.get(mode).unwrap_or(&defaults);
        let mut columns = self.columns();
        for preference in preferred.iter().chain(&defaults) {
            let Some(previous) = columns
                .iter()
                .position(|column| column.id().as_deref() == Some(preference.key.as_str()))
            else {
                continue;
            };
            let column = columns.remove(previous);
            if previous != 0 {
                let position = self.table.columns().n_items() - columns.len() as u32 - 1;
                self.table.remove_column(&column);
                self.table.insert_column(position, &column);
            }
            column.set_fixed_width(preference.width.clamp(48, 2200));
            column.set_visible(preference.key == "name" || preference.visible);
        }
        drop(current);
        while let Some(child) = self.choices.first_child() {
            self.choices.remove(&child);
        }
        for column in self.columns() {
            let check = gtk::CheckButton::with_label(column.title().as_deref().unwrap_or(""));
            check.set_active(column.is_visible());
            check.set_sensitive(column.id().as_deref() != Some("name"));
            check.connect_toggled(move |check| column.set_visible(check.is_active()));
            self.choices.append(&check);
        }
    }

    pub fn save(&self) {
        self.capture();
        let current = self.current.borrow();
        let previous = self.saved.borrow();
        if *current == *previous {
            return;
        }
        let mut layouts = read_layouts(&self.path);
        for (mode, layout) in current.iter() {
            if previous.get(mode) != Some(layout) {
                layouts.insert(mode.clone(), layout.clone());
            }
        }
        for mode in previous.keys().filter(|mode| !current.contains_key(*mode)) {
            layouts.remove(mode);
        }
        let result = (|| -> Result<(), Box<dyn std::error::Error>> {
            let folder = self.path.parent().unwrap();
            std::fs::create_dir_all(folder)?;
            let temp = folder.join(format!(".columns-{}.json", glib::uuid_string_random()));
            let data = serde_json::to_vec(&layouts)?;
            let result =
                std::fs::write(&temp, data).and_then(|()| std::fs::rename(&temp, &self.path));
            if result.is_err() {
                let _ = std::fs::remove_file(temp);
            }
            result?;
            Ok(())
        })();
        if let Err(error) = result {
            eprintln!(
                "{} {error}",
                tr(
                    "Spalten konnten nicht gespeichert werden.",
                    "Could not save result columns."
                )
            );
        }
    }
}

fn read_layouts(path: &std::path::Path) -> Layouts {
    std::fs::read(path)
        .ok()
        .and_then(|data| serde_json::from_slice(&data).ok())
        .unwrap_or_default()
}

fn defaults(mode: &str, quick: bool) -> Vec<Column> {
    let visible: &[&str] = match (mode, quick) {
        ("content" | "document" | "metadata", true) => &["name", "location", "folder"],
        ("content" | "document" | "metadata", false) => {
            &["name", "location", "folder", "size", "modified"]
        }
        ("image", true) => &["name", "dimensions", "folder"],
        ("image", false) => &["name", "dimensions", "folder", "size", "type", "modified"],
        (_, true) => &["name", "folder"],
        _ => &["name", "folder", "size", "type", "modified"],
    };
    visible
        .iter()
        .copied()
        .chain(
            COLUMNS
                .iter()
                .map(|(key, _, _)| *key)
                .filter(|key| !visible.contains(key)),
        )
        .map(|key| {
            let (_, _, mut width) = COLUMNS
                .iter()
                .find(|(name, _, _)| *name == key)
                .copied()
                .unwrap();
            if quick && visible.contains(&"location") {
                width = match key {
                    "name" => 190,
                    "location" => 175,
                    "folder" => 240,
                    _ => width,
                };
            }
            Column {
                key: key.to_owned(),
                visible: visible.contains(&key),
                width,
            }
        })
        .collect()
}
