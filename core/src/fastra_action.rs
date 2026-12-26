use crate::{
    application::new_id,
    control::{ControlError, ControlSearchInput},
    engine::Engine,
    handoff::{self, FastraDelivery, HandoffStop, ResolvedSource, SocketFastraTransport},
    hit::Hit,
    i18n::tr,
    materialize::{MaterializationOutcome, Materializer},
};
use serde_json::{json, Value};
use std::{
    collections::VecDeque,
    sync::{mpsc, Arc},
    thread,
    time::Duration,
};

struct Job {
    stop: HandoffStop,
    status: Value,
    completion: Option<mpsc::Receiver<Result<FastraDelivery, ControlError>>>,
    terminal: bool,
}

impl Job {
    fn update(&mut self) -> Option<Value> {
        if self.terminal {
            return None;
        }
        let outcome = self.completion.as_ref()?.try_recv().ok()?;
        self.completion = None;
        self.terminal = true;
        let message = match outcome {
            Ok(delivery) => {
                self.status["state"] = json!("ready");
                self.status["fastra"] = delivery.receipt;
                tr(
                    "Fastra hat den Quelltext übernommen.",
                    "Fastra adopted the source text.",
                )
                .to_owned()
            }
            Err(error) => {
                self.status["state"] = json!(if error.code == "cancelled" {
                    "cancelled"
                } else {
                    "failed"
                });
                self.status["error"] = error.object();
                error.message
            }
        };
        Some(issue(&message))
    }

    fn cancel(&mut self) {
        if self.terminal {
            return;
        }
        self.stop.cancel();
        self.terminal = true;
        self.status["state"] = json!("cancelled");
        self.status["error"] = ControlError::new(
            "cancelled",
            tr("Übergabe abgebrochen.", "Handoff cancelled."),
        )
        .object();
        self.discard_receipt();
    }

    fn discard_receipt(&mut self) {
        if let Some(completion) = self.completion.take() {
            thread::spawn(move || {
                if let Ok(Ok(delivery)) = completion.recv() {
                    delivery.job.close(&mut SocketFastraTransport);
                }
            });
        }
    }
}

impl Drop for Job {
    fn drop(&mut self) {
        self.stop.cancel();
        self.discard_receipt();
    }
}

#[derive(Default)]
pub struct Jobs {
    jobs: VecDeque<Job>,
    issue: Option<Value>,
}

impl Jobs {
    pub fn start(
        &mut self,
        hit: Arc<Hit>,
        input: ControlSearchInput,
        run: String,
        engine: Engine,
        materializer: Materializer,
    ) -> Result<Value, String> {
        if self.jobs.iter().any(|job| !job.terminal) {
            return Err(tr(
                "Eine Fastra-Übergabe läuft bereits.",
                "A Fastra handoff is already in progress.",
            )
            .into());
        }
        handoff::validate_fastra_hit(&hit).map_err(|error| error.message)?;
        let id = new_id();
        let stop = HandoffStop::new();
        let worker_stop = stop.clone();
        let (send, completion) = mpsc::sync_channel(1);
        let status =
            json!({"id":id,"runID":run,"state":"preparing","identity":hit.identity().object()});
        thread::Builder::new()
            .name("favenio-fastra".into())
            .spawn(move || {
                let mut transport = SocketFastraTransport;
                let mut outcome = handoff::prepare_fastra_source(
                    &hit,
                    &input,
                    &run,
                    &engine.python,
                    &engine.script,
                    &worker_stop,
                    |hit, stop| resolve(&materializer, hit, stop),
                )
                .and_then(|source| {
                    handoff::deliver_fastra(source, &id, &worker_stop, &mut transport)
                });
                if let Err(cancelled) = worker_stop.check() {
                    if let Ok(delivery) = outcome {
                        delivery.job.close(&mut transport);
                    }
                    outcome = Err(cancelled);
                }
                if let Err(mpsc::SendError(Ok(delivery))) = send.send(outcome) {
                    delivery.job.close(&mut transport);
                }
            })
            .map_err(|error| error.to_string())?;
        self.jobs.push_back(Job {
            stop,
            status: status.clone(),
            completion: Some(completion),
            terminal: false,
        });
        if self.jobs.len() > 32 {
            self.jobs.pop_front();
        }
        self.issue = Some(issue(tr(
            "Fastra-Übergabe wird vorbereitet…",
            "Preparing Fastra handoff…",
        )));
        Ok(status)
    }

    pub fn status(&mut self, id: &Value, cancel: bool) -> Result<Value, String> {
        let job = self
            .jobs
            .iter_mut()
            .find(|job| &job.status["id"] == id)
            .ok_or_else(|| tr("Übergabeauftrag fehlt.", "Handoff job is missing."))?;
        self.issue = job.update().or(self.issue.take());
        if cancel {
            job.cancel();
        }
        Ok(job.status.clone())
    }

    pub fn poll(&mut self, events: &mut Vec<Value>) {
        events.extend(self.issue.take());
        events.extend(self.jobs.iter_mut().filter_map(Job::update));
    }
}

fn issue(message: &str) -> Value {
    json!({"kind":"handoffIssue","text":message})
}

fn resolve(
    manager: &Materializer,
    hit: &Hit,
    stop: &HandoffStop,
) -> Result<ResolvedSource, ControlError> {
    let request = manager.request(hit, false, true);
    loop {
        stop.check()?;
        match request.wait_timeout(Duration::from_millis(25)) {
            Some(MaterializationOutcome::Ready(file)) => {
                return Ok(ResolvedSource {
                    path: file.path.clone(),
                    lease: Box::new(file),
                })
            }
            Some(MaterializationOutcome::Failed(error)) => {
                return Err(ControlError::new("sourceUnavailable", error))
            }
            Some(MaterializationOutcome::Cancelled) => {
                return Err(ControlError::new(
                    "cancelled",
                    tr("Übergabe abgebrochen.", "Handoff cancelled."),
                ))
            }
            None => {}
        }
    }
}
