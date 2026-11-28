use favenio_core::{application::Application, engine::Engine};
use serde_json::{json, Value};
use std::io::{self, BufRead, Write};

fn main() -> io::Result<()> {
    let script = std::env::var_os("FAVENIO_ENGINE").ok_or(io::ErrorKind::NotFound)?;
    let engine = Engine {
        python: "/usr/bin/python3".into(),
        script: script.into(),
    };
    let mut application = Application::new(engine, std::env::temp_dir())?;
    let mut output = io::stdout().lock();
    for line in io::stdin().lock().lines() {
        let request = line?;
        let result = serde_json::from_str::<Value>(&request)
            .map_err(|error| error.to_string())
            .and_then(|request| application.call(&request));
        let response = match result {
            Ok(mut response) => {
                response["ok"] = Value::Bool(true);
                response
            }
            Err(error) => json!({"ok":false,"error":error}),
        };
        writeln!(output, "{response}")?;
        output.flush()?;
    }
    Ok(())
}
