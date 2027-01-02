use super::*;
use favenio_core::{content::ContentSourceGeneration, hit::Hit};
use std::{
    io::Read,
    path::Path,
    process::Stdio,
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc, Arc,
    },
    time::Instant,
};

pub(super) struct RegionProof {
    generation: ContentSourceGeneration,
    source: Vec<u8>,
    region: [f64; 4],
    pdf: bool,
}

impl RegionProof {
    pub fn from_hit(raw: &str, page: u64) -> Option<Self> {
        let hit = Hit::parse(raw)?;
        let source = hit.identity().filesystem_path_data().to_vec();
        let generation = hit.document_generation?;
        let position = hit.document_position?;
        // Andere Leser können eine andere Geometrie oder Orientierung verwenden.
        let pdf = match (position.reader, position.value["kind"].as_str()?) {
            ("tesseract-image-v1", "imageOCR") => false,
            ("poppler-tesseract-v1", "pdfOCR") if position.value["page"].as_u64() == Some(page) => {
                true
            }
            _ => return None,
        };
        let region = serde_json::from_value(position.value["region"].clone()).ok()?;
        Some(Self {
            generation,
            source,
            region,
            pdf,
        })
    }

    fn current(&self) -> bool {
        ContentSourceGeneration::current(&self.source, false).as_ref() == Some(&self.generation)
    }
}

pub(super) struct RenderTask {
    pub receiver: mpsc::Receiver<Result<Value, String>>,
    workspace: PathBuf,
    cancelled: Arc<AtomicBool>,
}
impl Drop for RenderTask {
    fn drop(&mut self) {
        self.cancelled.store(true, Ordering::Relaxed);
        let _ = std::fs::remove_dir_all(&self.workspace);
    }
}
impl RenderTask {
    pub fn start(
        path: &Path,
        encoding: &str,
        page: u64,
        edge: u32,
        proof: Option<RegionProof>,
    ) -> Result<Self, String> {
        let workspace =
            std::env::temp_dir().join(format!("favenio-render-{}", glib::uuid_string_random()));
        use std::os::unix::fs::DirBuilderExt;
        std::fs::DirBuilder::new()
            .mode(0o700)
            .create(&workspace)
            .map_err(|e| e.to_string())?;
        let path = path.to_owned();
        let encoding = encoding.to_owned();
        let destination = workspace.clone();
        let helper = std::env::current_exe()
            .map_err(|e| e.to_string())?
            .parent()
            .unwrap()
            .join("helpers/favenio-preview");
        let (sender, receiver) = mpsc::channel();
        let cancelled = Arc::new(AtomicBool::new(false));
        let cancel = cancelled.clone();
        std::thread::spawn(move || {
            let result = (|| -> Result<Value, String> {
                let verified_before = proof.as_ref().is_some_and(RegionProof::current);
                let mut command = std::process::Command::new("/usr/bin/python3");
                command
                    .arg("-B")
                    .arg(helper)
                    .arg(path)
                    .arg(&destination)
                    .arg(encoding)
                    .arg(page.to_string())
                    .arg(edge.to_string())
                    .stdin(Stdio::null())
                    .stdout(Stdio::piped())
                    .stderr(Stdio::null());
                apply_language_env(&mut command);
                let mut child = command.spawn().map_err(|e| e.to_string())?;
                let stdout = child
                    .stdout
                    .take()
                    .ok_or(tr("Vorschaustrom fehlt.", "Preview stream missing."))?;
                let reader = std::thread::spawn(move || {
                    let mut bytes = Vec::new();
                    stdout
                        .take(2_097_153)
                        .read_to_end(&mut bytes)
                        .map(|_| bytes)
                });
                let started = Instant::now();
                let status = loop {
                    if cancel.load(Ordering::Relaxed) || started.elapsed() > Duration::from_secs(15)
                    {
                        let _ = child.kill();
                        let _ = child.wait();
                        let _ = reader.join();
                        return Err(tr(
                            "Vorschau abgebrochen oder Zeitgrenze erreicht.",
                            "Preview cancelled or timed out.",
                        )
                        .into());
                    }
                    match child.try_wait() {
                        Ok(Some(status)) => break status,
                        Ok(None) => std::thread::sleep(Duration::from_millis(20)),
                        Err(error) => {
                            let _ = child.kill();
                            let _ = child.wait();
                            let _ = reader.join();
                            return Err(error.to_string());
                        }
                    }
                };
                let bytes = reader
                    .join()
                    .map_err(|_| tr("Vorschauleser abgebrochen.", "Preview reader aborted."))?
                    .map_err(|e| e.to_string())?;
                if !status.success() || bytes.len() > 2_097_152 {
                    return Err(tr(
                        "Vorschau lieferte keine begrenzte Antwort.",
                        "Preview did not return a bounded response.",
                    )
                    .into());
                }
                let mut result: Value =
                    serde_json::from_slice(&bytes).map_err(|e| e.to_string())?;
                if let Some(proof) =
                    proof.filter(|proof| result["kind"] == "image" && result["pdf"] == proof.pdf)
                {
                    if verified_before && proof.current() {
                        result["verifiedRegion"] = json!(proof.region);
                    } else {
                        result["regionSourceChanged"] = json!(true);
                    }
                }
                Ok(result)
            })();
            if cancel.load(Ordering::Relaxed) {
                let _ = std::fs::remove_dir_all(&destination);
            }
            let _ = sender.send(result);
        });
        Ok(Self {
            receiver,
            workspace,
            cancelled,
        })
    }
}
