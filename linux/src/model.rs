use favenio_core::{application::Application, engine::Engine, i18n::tr};
use serde::{de::DeserializeOwned, Serialize};
use serde_json::Value;
use std::{
    cell::RefCell,
    path::{Path, PathBuf},
};

pub struct Model(pub(super) RefCell<Application>);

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
        Application::new(engine, std::env::temp_dir())
            .map(|application| Self(RefCell::new(application)))
            .map_err(|error| error.to_string())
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
