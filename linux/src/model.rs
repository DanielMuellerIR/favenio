use favenio_core::{application::Application, engine::Engine};
use serde::{de::DeserializeOwned, Deserialize, Serialize};
use serde_json::Value;
use std::{
    cell::RefCell,
    path::{Path, PathBuf},
};

#[derive(Deserialize)]
pub(super) struct ResponseStatus {
    ok: bool,
    error: Option<String>,
}

impl ResponseStatus {
    fn check(&self) -> Result<(), String> {
        if self.ok {
            Ok(())
        } else {
            Err(self
                .error
                .clone()
                .unwrap_or_else(|| "Ungültige Antwort.".into()))
        }
    }
}

pub(super) trait BridgeReply: DeserializeOwned {
    fn status(&self) -> &ResponseStatus;
}

impl BridgeReply for ResponseStatus {
    fn status(&self) -> &ResponseStatus {
        self
    }
}

pub struct Model(pub(super) RefCell<Application>);

impl Model {
    pub fn load(directory: &Path) -> Result<Self, String> {
        let script = directory.join("favenio.py");
        if !script.is_file() {
            return Err("favenio.py nicht gefunden.".into());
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
        let mut response = self.0.borrow_mut().call(&request)?;
        response["ok"] = Value::Bool(true);
        Ok(response)
    }

    pub(super) fn request<T: BridgeReply>(&self, request: &impl Serialize) -> Result<T, String> {
        let value = serde_json::to_value(request).map_err(|error| error.to_string())?;
        let answer = self.call(value)?;
        let reply: T = serde_json::from_value(answer).map_err(|error| error.to_string())?;
        reply.status().check()?;
        Ok(reply)
    }
}
