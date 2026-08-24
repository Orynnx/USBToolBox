//! HID Job 平面：长批次按键永远不占用 USB 控制线程。

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use crate::usb_sub::{HidKeyboardWriter, KeyChord, UsbError, UsbResult};

const MAX_RETAINED_JOBS: usize = 32;
const CANCEL_WAIT: Duration = Duration::from_millis(250);

#[derive(Clone)]
pub struct HidJobManager {
    inner: Arc<Mutex<Jobs>>,
}

struct Jobs {
    next_id: u64,
    records: HashMap<String, JobRecord>,
}

struct JobRecord {
    generation: u64,
    total: usize,
    completed: usize,
    phase: JobPhase,
    error: Option<String>,
    cancel: Arc<AtomicBool>,
    invalidated: bool,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum JobPhase {
    Queued,
    Running,
    Completed,
    Cancelled,
    Failed,
    SessionInvalidated,
}

impl JobPhase {
    const fn is_terminal(self) -> bool {
        matches!(
            self,
            Self::Completed | Self::Cancelled | Self::Failed | Self::SessionInvalidated
        )
    }

    const fn as_str(self) -> &'static str {
        match self {
            Self::Queued => "queued",
            Self::Running => "running",
            Self::Completed => "completed",
            Self::Cancelled => "cancelled",
            Self::Failed => "failed",
            Self::SessionInvalidated => "session_invalidated",
        }
    }
}

impl Default for HidJobManager {
    fn default() -> Self {
        Self {
            inner: Arc::new(Mutex::new(Jobs {
                next_id: 1,
                records: HashMap::new(),
            })),
        }
    }
}

impl HidJobManager {
    pub fn start(
        &self,
        generation: u64,
        endpoint_path: PathBuf,
        udc_state_path: PathBuf,
        strokes: Vec<KeyChord>,
        interval: Duration,
    ) -> UsbResult<String> {
        if strokes.is_empty() || strokes.len() > 128 {
            return Err(UsbError::InvalidInput(
                "HID Job 必须包含 1 到 128 个 strokes".into(),
            ));
        }
        let (job_id, cancel) = {
            let mut jobs = self
                .inner
                .lock()
                .map_err(|_| UsbError::Unavailable("HID Job 状态锁已损坏".into()))?;
            let job_id = format!("hid-{}", jobs.next_id);
            jobs.next_id = jobs.next_id.saturating_add(1);
            let cancel = Arc::new(AtomicBool::new(false));
            jobs.records.insert(
                job_id.clone(),
                JobRecord {
                    generation,
                    total: strokes.len(),
                    completed: 0,
                    phase: JobPhase::Queued,
                    error: None,
                    cancel: Arc::clone(&cancel),
                    invalidated: false,
                },
            );
            trim_finished(&mut jobs.records);
            (job_id, cancel)
        };
        let state = Arc::clone(&self.inner);
        let worker_job_id = job_id.clone();
        thread::Builder::new()
            .name(format!("hyperusbd-hid-{job_id}"))
            .spawn(move || {
                run_job(
                    state,
                    worker_job_id,
                    cancel,
                    endpoint_path,
                    udc_state_path,
                    strokes,
                    interval,
                )
            })
            .map_err(|error| UsbError::Unavailable(format!("启动 HID Job 失败：{error}")))?;
        Ok(job_id)
    }

    /// 请求取消指定 generation 的所有作业，并只等待一个明确上限。端点背压
    /// 不能把 Apply/Restore 无限期卡住；作业稍后会自行收敛为 terminal state。
    pub fn invalidate_generation(&self, generation: u64) {
        let cancelled = self.request_cancel(|record| record.generation == generation, true);
        self.wait_for_terminal(&cancelled, CANCEL_WAIT);
    }

    pub fn cancel_all(&self) {
        let cancelled = self.request_cancel(|_| true, false);
        self.wait_for_terminal(&cancelled, CANCEL_WAIT);
    }

    pub fn status_json(&self, job_id: &str) -> serde_json::Value {
        match self.inner.lock() {
            Ok(jobs) => jobs.records.get(job_id).map_or_else(
                || serde_json::json!({"jobId": job_id, "state": "unknown"}),
                |record| job_json(job_id, record),
            ),
            Err(_) => {
                serde_json::json!({"jobId": job_id, "state": "failed", "error": "job_state_poisoned"})
            }
        }
    }

    pub fn cancel_json(&self, job_id: &str) -> serde_json::Value {
        match self.inner.lock() {
            Ok(mut jobs) => match jobs.records.get_mut(job_id) {
                Some(record) if !record.phase.is_terminal() => {
                    record.cancel.store(true, Ordering::Release);
                    record.invalidated = false;
                    serde_json::json!({"jobId": job_id, "accepted": true})
                }
                Some(record) => serde_json::json!({
                    "jobId": job_id,
                    "accepted": false,
                    "state": record.phase.as_str(),
                }),
                None => serde_json::json!({"jobId": job_id, "accepted": false, "state": "unknown"}),
            },
            Err(_) => serde_json::json!({"jobId": job_id, "accepted": false, "state": "failed"}),
        }
    }

    pub fn summaries_json(&self) -> Vec<serde_json::Value> {
        self.inner.lock().map_or_else(
            |_| Vec::new(),
            |jobs| {
                jobs.records
                    .iter()
                    .map(|(id, record)| job_json(id, record))
                    .collect()
            },
        )
    }

    fn request_cancel(
        &self,
        predicate: impl Fn(&JobRecord) -> bool,
        invalidated: bool,
    ) -> Vec<String> {
        self.inner.lock().map_or_else(
            |_| Vec::new(),
            |mut jobs| {
                jobs.records
                    .iter_mut()
                    .filter_map(|(id, record)| {
                        if !record.phase.is_terminal() && predicate(record) {
                            record.cancel.store(true, Ordering::Release);
                            record.invalidated = invalidated;
                            Some(id.clone())
                        } else {
                            None
                        }
                    })
                    .collect()
            },
        )
    }

    fn wait_for_terminal(&self, job_ids: &[String], timeout: Duration) {
        let deadline = Instant::now() + timeout;
        while Instant::now() < deadline {
            let finished = self.inner.lock().map_or(true, |jobs| {
                job_ids.iter().all(|id| {
                    jobs.records
                        .get(id)
                        .is_none_or(|record| record.phase.is_terminal())
                })
            });
            if finished {
                return;
            }
            thread::sleep(Duration::from_millis(10));
        }
    }
}

fn run_job(
    state: Arc<Mutex<Jobs>>,
    job_id: String,
    cancel: Arc<AtomicBool>,
    endpoint_path: PathBuf,
    udc_state_path: PathBuf,
    strokes: Vec<KeyChord>,
    interval: Duration,
) {
    if cancel.load(Ordering::Acquire) {
        finish_cancelled(&state, &job_id);
        return;
    }
    let mut writer = match HidKeyboardWriter::open(endpoint_path, udc_state_path) {
        Ok(writer) => writer,
        Err(error) => {
            if cancel.load(Ordering::Acquire) {
                finish_cancelled(&state, &job_id);
            } else {
                finish(&state, &job_id, JobPhase::Failed, Some(error.to_string()));
            }
            return;
        }
    };
    update_phase(&state, &job_id, JobPhase::Running);
    for (index, stroke) in strokes.iter().enumerate() {
        if cancel.load(Ordering::Acquire) {
            let _ = writer.key_up_all();
            finish_cancelled(&state, &job_id);
            return;
        }
        if let Err(error) = writer.send_chord(stroke) {
            let _ = writer.key_up_all();
            if cancel.load(Ordering::Acquire) {
                finish_cancelled(&state, &job_id);
            } else {
                finish(&state, &job_id, JobPhase::Failed, Some(error.to_string()));
            }
            return;
        }
        update_completed(&state, &job_id, index + 1);
        if index + 1 < strokes.len() && !interval.is_zero() {
            thread::sleep(interval);
        }
    }
    finish(&state, &job_id, JobPhase::Completed, None);
}

fn update_phase(state: &Arc<Mutex<Jobs>>, job_id: &str, phase: JobPhase) {
    if let Ok(mut jobs) = state.lock() {
        if let Some(record) = jobs.records.get_mut(job_id) {
            record.phase = phase;
        }
    }
}

fn update_completed(state: &Arc<Mutex<Jobs>>, job_id: &str, completed: usize) {
    if let Ok(mut jobs) = state.lock() {
        if let Some(record) = jobs.records.get_mut(job_id) {
            record.completed = completed;
        }
    }
}

fn finish(state: &Arc<Mutex<Jobs>>, job_id: &str, phase: JobPhase, error: Option<String>) {
    if let Ok(mut jobs) = state.lock() {
        if let Some(record) = jobs.records.get_mut(job_id) {
            record.phase = phase;
            record.error = error;
        }
    }
}

fn finish_cancelled(state: &Arc<Mutex<Jobs>>, job_id: &str) {
    if let Ok(mut jobs) = state.lock() {
        if let Some(record) = jobs.records.get_mut(job_id) {
            record.phase = if record.invalidated {
                JobPhase::SessionInvalidated
            } else {
                JobPhase::Cancelled
            };
        }
    }
}

fn job_json(job_id: &str, record: &JobRecord) -> serde_json::Value {
    serde_json::json!({
        "jobId": job_id,
        "generation": record.generation,
        "state": record.phase.as_str(),
        "completed": record.completed,
        "total": record.total,
        "error": record.error,
    })
}

fn trim_finished(records: &mut HashMap<String, JobRecord>) {
    if records.len() <= MAX_RETAINED_JOBS {
        return;
    }
    let remove = records
        .iter()
        .filter(|(_, record)| record.phase.is_terminal())
        .map(|(id, _)| id.clone())
        .take(records.len() - MAX_RETAINED_JOBS)
        .collect::<Vec<_>>();
    for id in remove {
        records.remove(&id);
    }
}
