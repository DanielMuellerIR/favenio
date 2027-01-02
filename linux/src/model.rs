use favenio_core::{
    application::Application,
    duplicates::{DuplicateEvent, DuplicateJob},
    engine::Engine,
    hit::Hit,
    i18n::tr,
    materialize::Materializer,
};
use serde::{de::DeserializeOwned, Serialize};
use serde_json::Value;
use std::{
    cell::RefCell,
    path::{Path, PathBuf},
    sync::Arc,
};

pub struct Model(pub(super) RefCell<Application>, Engine);

impl Model {
    pub fn load(directory: &Path) -> Result<Self, String> {
        let script = directory.join("favenio.py");
        if !script.is_file() {
            return Err(tr("favenio.py nicht gefunden.", "favenio.py not found.").into());
        }
        let engine = Engine {
            python: std::env::var_os("FAVENIO_PYTHON")
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("/usr/bin/python3")),
            script,
        };
        Application::new(engine.clone(), std::env::temp_dir())
            .map(|application| Self(RefCell::new(application), engine))
            .map_err(|error| error.to_string())
    }

    pub(super) fn command(&self) -> std::process::Command {
        let mut command = self.1.command();
        command.arg(&self.1.script);
        command
    }

    pub(super) fn duplicate_job<'a>(
        &self,
        rows: impl Iterator<Item = &'a str>,
        events: impl FnMut(DuplicateEvent) + Send + 'static,
    ) -> Result<DuplicateJob, String> {
        let hits = rows
            .map(|row| Hit::parse(row).map(Arc::new))
            .collect::<Option<_>>()
            .ok_or_else(|| {
                tr(
                    "Ungültiger Treffer in der Merkliste.",
                    "Invalid saved result.",
                )
            })?;
        let materializer = Materializer::new(self.1.clone(), std::env::temp_dir())
            .map_err(|error| error.to_string())?;
        DuplicateJob::start(hits, &self.1, materializer, false, events)
    }

    pub fn call(&self, request: Value) -> Result<Value, String> {
        self.0.borrow_mut().call(&request)
    }

    pub(super) fn request<T: DeserializeOwned>(
        &self,
        request: &impl Serialize,
    ) -> Result<T, String> {
        let value = serde_json::to_value(request).map_err(|error| error.to_string())?;
        let answer = self.call(value)?;
        serde_json::from_value(answer).map_err(|error| error.to_string())
    }
}
