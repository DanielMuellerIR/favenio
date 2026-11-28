use crate::model::{BridgeReply, Model, ResponseStatus};
pub(super) use favenio_core::{application::Projection, hit::ProjectionRow};
use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Configuration {
    pub pattern: String,
    pub roots: Vec<String>,
    pub options: Vec<SearchOption>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub root_bytes: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub continuation: Option<Value>,
}

#[derive(Clone, PartialEq, Serialize)]
pub(super) struct SearchOption {
    name: String,
    value: String,
}

impl SearchOption {
    pub fn new(name: &str, value: impl Into<String>) -> Self {
        Self {
            name: name.to_owned(),
            value: value.into(),
        }
    }
}

#[derive(Serialize)]
pub(super) struct ResultOrder<'a> {
    #[serde(rename = "runID")]
    pub run_id: &'a str,
    pub sort: &'a str,
    pub ascending: bool,
}

#[derive(Serialize)]
#[serde(
    tag = "operation",
    rename_all = "camelCase",
    rename_all_fields = "camelCase"
)]
enum SearchRequest<'a> {
    Arguments {
        #[serde(flatten)]
        configuration: Configuration,
    },
    Start {
        #[serde(flatten)]
        configuration: Configuration,
        quick: bool,
        content_preview: bool,
        #[serde(skip_serializing_if = "Option::is_none")]
        date_reference_time: Option<&'a Value>,
    },
    Poll {
        #[serde(rename = "runID")]
        run_id: &'a str,
    },
    ResultState {
        #[serde(flatten)]
        order: ResultOrder<'a>,
    },
    Page {
        #[serde(flatten)]
        order: ResultOrder<'a>,
        offset: usize,
        limit: usize,
        #[serde(skip_serializing_if = "Option::is_none")]
        generation: Option<u64>,
    },
    ExportCurrent {
        #[serde(flatten)]
        order: ResultOrder<'a>,
        format: &'a str,
        #[serde(skip_serializing_if = "Option::is_none")]
        indices: Option<Vec<u64>>,
    },
}

#[derive(Deserialize)]
struct Started {
    #[serde(flatten)]
    status: ResponseStatus,
    #[serde(rename = "runID")]
    run_id: String,
}

#[derive(Deserialize)]
struct Polled {
    #[serde(flatten)]
    status: ResponseStatus,
    events: Vec<Value>,
}

#[derive(Deserialize)]
struct Exported {
    #[serde(flatten)]
    status: ResponseStatus,
    data: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct ResultPage {
    #[serde(flatten)]
    status: ResponseStatus,
    pub generation: u64,
    pub hits: Vec<Value>,
    pub count: u64,
    pub next_offset: u64,
    pub has_more: bool,
}

#[derive(Deserialize)]
pub(super) struct ResultState {
    #[serde(flatten)]
    status: ResponseStatus,
    pub generation: u64,
    pub count: u64,
}

macro_rules! bridge_replies {
    ($($reply:ty),+ $(,)?) => {$(
        impl BridgeReply for $reply {
            fn status(&self) -> &ResponseStatus {
                &self.status
            }
        }
    )+};
}

bridge_replies!(Started, Polled, Exported, ResultPage, ResultState);

impl Model {
    pub(super) fn validate_search(&self, configuration: Configuration) -> Result<(), String> {
        self.request::<ResponseStatus>(&SearchRequest::Arguments { configuration })
            .map(|_| ())
    }

    pub(super) fn start(
        &self,
        configuration: Configuration,
        quick: bool,
        content_preview: bool,
        date_reference_time: Option<&Value>,
    ) -> Result<String, String> {
        self.request::<Started>(&SearchRequest::Start {
            configuration,
            quick,
            content_preview,
            date_reference_time,
        })
        .map(|reply| reply.run_id)
    }

    pub(super) fn poll(&self, run_id: &str) -> Result<Vec<Value>, String> {
        self.request::<Polled>(&SearchRequest::Poll { run_id })
            .map(|reply| reply.events)
    }

    pub(super) fn projection(
        &self,
        order: ResultOrder<'_>,
        mode: &str,
        collapsed: Vec<&str>,
        collapse_all: bool,
    ) -> Result<Projection, String> {
        let collapsed = collapsed.into_iter().map(str::to_owned).collect();
        self.0.borrow_mut().project(
            order.run_id,
            order.sort,
            order.ascending,
            mode,
            &collapsed,
            collapse_all,
        )
    }

    pub(super) fn result_state(&self, order: ResultOrder<'_>) -> Result<ResultState, String> {
        self.request(&SearchRequest::ResultState { order })
    }

    pub(super) fn page(
        &self,
        order: ResultOrder<'_>,
        offset: usize,
        limit: usize,
        generation: Option<u64>,
    ) -> Result<ResultPage, String> {
        self.request(&SearchRequest::Page {
            order,
            offset,
            limit,
            generation,
        })
    }

    pub(super) fn export_current(
        &self,
        order: ResultOrder<'_>,
        format: &str,
        indices: Option<Vec<u64>>,
    ) -> Result<String, String> {
        self.request::<Exported>(&SearchRequest::ExportCurrent {
            order,
            format,
            indices,
        })
        .map(|reply| reply.data)
    }
}
