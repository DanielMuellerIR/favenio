use super::*;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Empty {
    Hidden,
    Scope,
    Idle,
    Running,
    NoMatches,
    Filter,
    Partial,
    Failed,
    Recorded,
}

pub(super) struct SearchState {
    pub banner: gtk::Box,
    banner_caption: gtk::Label,
    rerun: gtk::Button,
    pub empty: gtk::Box,
    empty_caption: gtk::Label,
    empty_action: gtk::Button,
    empty_state: std::cell::Cell<Empty>,
}

impl SearchState {
    pub fn new() -> Self {
        let banner = row();
        banner.set_visible(false);
        let banner_caption = label("");
        banner_caption.set_hexpand(true);
        banner_caption.set_wrap(true);
        banner_caption.add_css_class("dim-label");
        let rerun = gtk::Button::with_label(tr("Neu suchen", "Search Again"));
        banner.append(&banner_caption);
        banner.append(&rerun);

        let empty = column();
        empty.set_halign(gtk::Align::Center);
        empty.set_valign(gtk::Align::Center);
        empty.set_margin_start(24);
        empty.set_margin_end(24);
        empty.set_visible(false);
        let empty_caption = label("");
        empty_caption.set_xalign(0.5);
        empty_caption.set_wrap(true);
        empty_caption.set_justify(gtk::Justification::Center);
        empty_caption.add_css_class("dim-label");
        let empty_action = gtk::Button::new();
        empty_action.set_halign(gtk::Align::Center);
        empty.append(&empty_caption);
        empty.append(&empty_action);
        Self {
            banner,
            banner_caption,
            rerun,
            empty,
            empty_caption,
            empty_action,
            empty_state: std::cell::Cell::new(Empty::Hidden),
        }
    }

    fn set_empty(&self, state: Empty) {
        if self.empty_state.replace(state) == state {
            return;
        }
        let (caption, action) = match state {
            Empty::Hidden => ("", ""),
            Empty::Scope => (
                tr(
                    "In welchen Ordnern möchtest du suchen?",
                    "Where would you like to search?",
                ),
                tr("Suchbereich wählen", "Choose Scope"),
            ),
            Empty::Idle => (
                tr(
                    "Ein Muster oder einen Suchfilter eingeben.",
                    "Enter a pattern or a search filter.",
                ),
                tr("Suchfeld fokussieren", "Focus Search"),
            ),
            Empty::Running => (
                tr(
                    "Erste Treffer werden gesucht …",
                    "Looking for the first results…",
                ),
                "",
            ),
            Empty::NoMatches => (
                tr(
                    "Keine Treffer. Prüfe Suchbegriff, Bereiche oder Filter.",
                    "No results. Check the pattern, scopes, or filters.",
                ),
                tr("Suchanfrage bearbeiten", "Edit Search"),
            ),
            Empty::Filter => (
                tr(
                    "Der Pfadfilter blendet alle Treffer aus.",
                    "The path filter hides all results.",
                ),
                tr("Pfadfilter leeren", "Clear Path Filter"),
            ),
            Empty::Partial => (
                tr(
                    "Die Suche endete vor dem ersten Treffer.",
                    "The search ended before finding a result.",
                ),
                tr("Neu suchen", "Search Again"),
            ),
            Empty::Failed => (
                tr(
                    "Die Suche ist fehlgeschlagen. Die Fußzeile zeigt den Grund.",
                    "The search failed. See the status for the reason.",
                ),
                tr("Erneut versuchen", "Try Again"),
            ),
            Empty::Recorded => (
                tr(
                    "Die Aufzeichnung enthält keine Treffer.",
                    "The recording contains no results.",
                ),
                tr("Neu suchen", "Search Again"),
            ),
        };
        self.empty_caption.set_text(caption);
        self.empty_action.set_label(action);
        self.empty_action.set_visible(!action.is_empty());
        self.empty.set_visible(state != Empty::Hidden);
    }
}

pub(super) fn connect(ui: &Rc<Ui>) {
    let weak = Rc::downgrade(ui);
    ui.states.rerun.connect_clicked(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.start();
        }
    });
    let weak = Rc::downgrade(ui);
    ui.states.empty_action.connect_clicked(move |_| {
        let Some(ui) = weak.upgrade() else { return };
        match ui.states.empty_state.get() {
            Empty::Scope => ui.choose_root(),
            Empty::Idle | Empty::NoMatches => {
                ui.query.grab_focus();
            }
            Empty::Filter => {
                ui.results.path_filter.set_text("");
                ui.set_context_filter(None);
            }
            Empty::Partial | Empty::Failed | Empty::Recorded => ui.start(),
            _ => {}
        }
    });
}

impl Ui {
    pub(super) fn refresh_search_state(&self) {
        if self.inputs_dirty.replace(false) {
            let previous = self.last_configuration.borrow();
            self.criteria_changed
                .set(previous.as_ref().is_some_and(|previous| {
                    let mut current = self.configuration();
                    current.continuation = None;
                    current != *previous
                }));
        }
        let phase = self.run_state.borrow();
        let stale_message = if self.criteria_changed.get() {
            tr(
                "Suchanfrage geändert · Treffer der vorherigen Suche",
                "Search changed · results from the previous search",
            )
        } else if *phase == "recorded" {
            tr("Aufgezeichnete Treffer", "Recorded Results")
        } else {
            ""
        };
        if self.states.banner_caption.text() != stale_message {
            self.states.banner_caption.set_text(stale_message);
            self.states.banner.set_visible(!stale_message.is_empty());
        }
        let state = if self.results.store.n_items() != 0 {
            Empty::Hidden
        } else if !self.root_confirmed.get() {
            Empty::Scope
        } else if self.has_path_filter() && !self.all_hits.borrow().is_empty() {
            Empty::Filter
        } else {
            match phase.as_str() {
                "idle" => Empty::Idle,
                "running" => Empty::Running,
                "failed" => Empty::Failed,
                "cancelled" => Empty::Partial,
                "recorded" => Empty::Recorded,
                _ => Empty::NoMatches,
            }
        };
        self.states.set_empty(state);
    }
}
