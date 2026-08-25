//! Root Unix Socket Daemon 与唯一 USB 控制线程。

use std::collections::VecDeque;
use std::path::Path;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use log::{error, warn};

use crate::usb_sub::usb_config::{load_configuration, probe_image};
use crate::usb_sub::usb_protocol::{
    ApiError, ApiErrorCode, ApiResponse, V2ApplyEnvelope, V2ControlRequest, V2HidJobStartEnvelope,
};
use crate::usb_sub::{
    HidJobManager, HidKeyboardWriter, UsbConfiguration, UsbError, UsbRuntimeConfig,
    UsbRuntimeState, UsbSession, UsbTargetState,
};

pub const WORK_DIRECTORY: &str = "/data/adb/usb_sub";
pub const SOCKET_PATH: &str = "/data/adb/usb_sub/usb.sock";
pub const LOCK_PATH: &str = "/data/adb/usb_sub/usb.lock";

pub fn run() -> Result<(), String> {
    platform::run()
}

pub fn restore() -> Result<(), String> {
    platform::restore()
}

struct UsbController {
    instance_id: String,
    generation: u64,
    runtime: UsbRuntimeConfig,
    session: Option<UsbSession>,
    keyboard: Option<HidKeyboardWriter>,
    jobs: HidJobManager,
    v2_manager_revision: Option<(String, u64)>,
    v2_recent_requests: VecDeque<(V2ApplyEnvelope, ApiResponse)>,
}

/// Read-only socket requests only consult this copy. It is refreshed after a
/// control command completes, so status and request.status never wait behind
/// a reconfiguration or a future HID worker.
#[cfg(unix)]
#[derive(Clone)]
struct CoreReadSnapshot {
    status: String,
    completed_requests: VecDeque<(String, u64, serde_json::Value)>,
}

impl UsbController {
    fn new(runtime: UsbRuntimeConfig) -> Self {
        Self {
            // A daemon restart always creates a fresh controller. Exposing a
            // process-local identifier lets Manager discard state cached for
            // the previous USB session instead of presenting it as current.
            instance_id: daemon_instance_id(),
            generation: 0,
            runtime,
            session: None,
            keyboard: None,
            jobs: HidJobManager::default(),
            v2_manager_revision: None,
            v2_recent_requests: VecDeque::new(),
        }
    }

    fn execute_v2(&mut self, request: V2ControlRequest) -> ApiResponse {
        match request {
            V2ControlRequest::V2HidJobStart(envelope) => self.v2_hid_job_start(envelope),
            V2ControlRequest::V2Apply(envelope) => self.v2_apply(envelope),
        }
    }

    fn v2_apply(&mut self, envelope: V2ApplyEnvelope) -> ApiResponse {
        if let Some((previous, response)) = self
            .v2_recent_requests
            .iter()
            .find(|(previous, _)| previous.request_id == envelope.request_id)
        {
            return if previous == &envelope {
                response.clone()
            } else {
                v2_error(
                    &envelope.id,
                    "request_conflict",
                    "validating",
                    "requestId 内容不一致",
                )
            };
        }
        if self
            .v2_manager_revision
            .as_ref()
            .is_some_and(|(manager, revision)| {
                manager == &envelope.manager_instance_id
                    && (envelope.revision < *revision
                        || (envelope.revision == *revision && !envelope.reconcile))
            })
        {
            return v2_error(
                &envelope.id,
                "stale_revision",
                "validating",
                "revision 已过期",
            );
        }
        if let Err(error) = validate_v2_config_path(&envelope.config_path) {
            return v2_error(
                &envelope.id,
                error.code.as_str(),
                "validating",
                &error.detail,
            );
        }
        let response = match if envelope.reconcile {
            self.reconcile(&envelope.config_path)
        } else {
            self.set(&envelope.config_path)
        } {
            Ok(()) => {
                self.v2_manager_revision =
                    Some((envelope.manager_instance_id.clone(), envelope.revision));
                ApiResponse::RawJson(
                    serde_json::json!({
                        "v": 2, "id": envelope.id, "ok": true,
                        "result": serde_json::from_str::<serde_json::Value>(&self.status_json()).unwrap_or(serde_json::Value::Null)
                    })
                    .to_string(),
                )
            }
            Err(error) => v2_error(&envelope.id, error.code.as_str(), "applying", &error.detail),
        };
        self.v2_recent_requests
            .push_back((envelope, response.clone()));
        if self.v2_recent_requests.len() > 16 {
            self.v2_recent_requests.pop_front();
        }
        response
    }

    fn status_json(&self) -> String {
        let observed_at = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis();
        let Some(session) = &self.session else {
            return serde_json::json!({
                "protocolVersion": 2,
                "instanceId": self.instance_id,
                "generation": self.generation,
                "observedAt": observed_at,
                "state": "android",
                "storageLuns": [],
                "keyboard": false,
                "serial": false,
                "uvc": false,
                "network": crate::usb_sub::NetStatus::disabled(),
                "endpoints": {"hidEndpoint": null, "serialEndpoint": null, "uvcSocketPath": null, "ncmIfname": null},
                "hidJobs": self.jobs.summaries_json(),
            })
            .to_string();
        };
        let profile = session.profile();
        let luns = profile
            .storage_luns
            .iter()
            .map(|lun| {
                serde_json::json!({
                    "imagePath": lun.image.as_ref().map(|path| path.to_string_lossy().into_owned()),
                    "readOnly": lun.read_only, "removable": lun.removable,
                    "cdrom": lun.cdrom, "noFua": lun.no_fua,
                })
            })
            .collect::<Vec<_>>();
        let endpoints = serde_json::json!({
            "hidEndpoint": session.hid_endpoint().ok().map(|path| path.to_string_lossy().into_owned()),
            "serialEndpoint": session.serial_endpoint().ok().map(|path| path.to_string_lossy().into_owned()),
            "uvcSocketPath": profile.uvc.as_ref().map(|_| crate::usb_sub::UVC_SOCKET_PATH),
            "ncmIfname": session.net_status().ifname,
        });
        serde_json::json!({
            "protocolVersion": 2,
            "instanceId": self.instance_id,
            "generation": self.generation,
            "observedAt": observed_at,
            "state": "active", "storageLuns": luns,
            "keyboard": profile.keyboard_enabled, "serial": profile.serial_enabled,
            "uvc": profile.uvc.is_some(), "network": session.net_status(),
            "udc": session.udc(), "endpoints": endpoints, "hidJobs": self.jobs.summaries_json(),
        })
        .to_string()
    }

    #[cfg(unix)]
    fn read_snapshot(&self) -> CoreReadSnapshot {
        let completed_requests = self
            .v2_recent_requests
            .iter()
            .map(|(envelope, response)| {
                let ApiResponse::RawJson(json) = response;
                let response = serde_json::from_str(json).unwrap_or_else(
                    |_| serde_json::json!({"ok": false, "error": "invalid_cached_response"}),
                );
                (envelope.request_id.clone(), envelope.revision, response)
            })
            .collect();
        CoreReadSnapshot {
            status: self.status_json(),
            completed_requests,
        }
    }

    fn set(&mut self, path: &Path) -> Result<(), ApiError> {
        let target = load_configuration(path)?;
        let boundary = self.requires_generation_boundary(&target);
        if boundary {
            self.jobs.invalidate_generation(self.generation);
        }
        match self.apply(target) {
            Ok(changed) => {
                if changed {
                    self.generation = self.generation.saturating_add(1);
                }
            }
            Err(error) => {
                // A failed replacement may already have unbound the UDC and
                // invalidated endpoints before its rollback. Never let old
                // data-plane writers survive that ambiguous boundary.
                if boundary {
                    self.generation = self.generation.saturating_add(1);
                }
                return Err(error);
            }
        }
        Ok(())
    }

    /// Reconcile never trusts an unchanged in-memory target as proof that the
    /// UDC and endpoint nodes still exist. A matching HyperUSB target is
    /// deliberately reconfigured, which creates a fresh Session Generation
    /// for every Manager data-plane adapter holding the old endpoints.
    fn reconcile(&mut self, path: &Path) -> Result<(), ApiError> {
        let target = load_configuration(path)?;
        let UsbTargetState::HyperUsb(configuration) = target else {
            return self.set(path);
        };
        let same_configuration = self
            .session
            .as_ref()
            .is_some_and(|session| session.configuration() == &configuration);
        if !same_configuration {
            return self.set(path);
        }
        self.jobs.invalidate_generation(self.generation);
        if let Err(error) = self.release_keyboard() {
            warn!("Boot release before reconcile failed: {error}");
        }
        match self
            .session
            .as_mut()
            .expect("matching configuration requires an active session")
            .reconfigure(configuration)
        {
            Ok(()) => {
                self.generation = self.generation.saturating_add(1);
                Ok(())
            }
            Err(error) => {
                self.generation = self.generation.saturating_add(1);
                Err(ApiError::new(ApiErrorCode::ApplyFailed, error.to_string()))
            }
        }
    }

    fn requires_generation_boundary(&self, target: &UsbTargetState) -> bool {
        match target {
            UsbTargetState::AndroidUsb => self.session.is_some(),
            UsbTargetState::HyperUsb(configuration) => self
                .session
                .as_ref()
                .is_none_or(|session| session.configuration() != configuration),
        }
    }

    fn probe_image(path: &Path) -> Result<serde_json::Value, ApiError> {
        let probe = probe_image(path)?;
        Ok(serde_json::json!({
            "path": probe.path.to_string_lossy(),
            "sizeBytes": probe.size_bytes,
        }))
    }

    fn apply(&mut self, target: UsbTargetState) -> Result<bool, ApiError> {
        match target {
            UsbTargetState::AndroidUsb => self.stop(),
            UsbTargetState::HyperUsb(configuration) => self.apply_hyperusb(configuration),
        }
    }

    fn apply_hyperusb(&mut self, configuration: UsbConfiguration) -> Result<bool, ApiError> {
        if self
            .session
            .as_ref()
            .is_some_and(|session| session.configuration() == &configuration)
        {
            return Ok(false);
        }

        if self.session.is_none() {
            self.session = Some(
                UsbSession::start(self.runtime.clone(), configuration).map_err(map_start_error)?,
            );
            return Ok(true);
        }

        if let Err(error) = self.release_keyboard() {
            warn!("Boot release before USB reconfiguration failed: {error}");
        }
        let result = self
            .session
            .as_mut()
            .expect("active session checked above")
            .reconfigure(configuration);
        match result {
            Ok(()) => Ok(true),
            Err(UsbError::RestoreFailed(detail)) => {
                Err(ApiError::new(ApiErrorCode::RestoreFailed, detail))
            }
            Err(error) => {
                let stopped = self
                    .session
                    .as_ref()
                    .is_some_and(|session| matches!(session.state(), UsbRuntimeState::Stopped));
                if stopped {
                    Err(ApiError::new(
                        ApiErrorCode::RestoreFailed,
                        error.to_string(),
                    ))
                } else {
                    Err(ApiError::new(ApiErrorCode::ApplyFailed, error.to_string()))
                }
            }
        }
    }

    fn v2_hid_job_start(&mut self, envelope: V2HidJobStartEnvelope) -> ApiResponse {
        let V2HidJobStartEnvelope {
            id,
            core_instance_id,
            generation,
            strokes,
            interval_ms,
        } = envelope;
        match self.start_hid_job(
            strokes,
            Duration::from_millis(u64::from(interval_ms)),
            Some((&core_instance_id, generation)),
        ) {
            Ok(job_id) => ApiResponse::RawJson(
                serde_json::json!({"v": 2, "id": id, "ok": true, "result": {"jobId": job_id}})
                    .to_string(),
            ),
            Err(error) => v2_error(&id, error.code.as_str(), "starting_job", &error.detail),
        }
    }

    fn start_hid_job(
        &mut self,
        strokes: Vec<crate::usb_sub::KeyChord>,
        interval: Duration,
        expected_token: Option<(&str, u64)>,
    ) -> Result<String, ApiError> {
        if expected_token.is_some_and(|(instance_id, generation)| {
            instance_id != self.instance_id || generation != self.generation
        }) {
            return Err(ApiError::new(
                ApiErrorCode::NotStarted,
                "HID Job 的 sessionToken 已失效",
            ));
        }
        let (endpoint, udc_state_path) = {
            let session = self
                .session
                .as_ref()
                .ok_or_else(|| ApiError::new(ApiErrorCode::NotStarted, "当前没有活动 USB 会话"))?;
            if !session.profile().keyboard_enabled {
                return Err(ApiError::new(
                    ApiErrorCode::BootDisabled,
                    "当前配置未启用 Boot Keyboard",
                ));
            }
            let writer = session.open_keyboard().map_err(internal_error)?;
            (
                writer.endpoint_path().to_path_buf(),
                session.udc_state_path(),
            )
        };
        self.release_keyboard().map_err(internal_error)?;
        self.jobs
            .start(self.generation, endpoint, udc_state_path, strokes, interval)
            .map_err(internal_error)
    }

    fn stop(&mut self) -> Result<bool, ApiError> {
        self.jobs.invalidate_generation(self.generation);
        let release_error = self.release_keyboard().err();
        let stop_result = match self.session.as_mut() {
            Some(session) => session.stop(),
            None => Ok(()),
        };
        match stop_result {
            Ok(()) => {
                self.session = None;
                match release_error {
                    Some(error) => Err(internal_error(error)),
                    None => Ok(true),
                }
            }
            Err(UsbError::RestoreFailed(detail)) => {
                Err(ApiError::new(ApiErrorCode::RestoreFailed, detail))
            }
            Err(error) => Err(internal_error(error)),
        }
    }

    fn release_keyboard(&mut self) -> Result<(), UsbError> {
        let Some(mut keyboard) = self.keyboard.take() else {
            return Ok(());
        };
        if let Err(error) = keyboard.key_up_all() {
            let _ = keyboard.key_up_all();
            return Err(error);
        }
        Ok(())
    }

    fn shutdown(&mut self) {
        self.jobs.cancel_all();
        if let Err(error) = self.stop() {
            error!("Daemon shutdown cleanup failed: {error}");
        }
    }
}

fn validate_v2_config_path(path: &Path) -> Result<(), ApiError> {
    let metadata = std::fs::symlink_metadata(path).map_err(|error| {
        ApiError::new(
            ApiErrorCode::ConfigNotFound,
            format!("v2 配置文件不可读取 {}：{error}", path.display()),
        )
    })?;
    if metadata.file_type().is_symlink() || !metadata.is_file() {
        return Err(ApiError::new(
            ApiErrorCode::InvalidConfigPath,
            "v2 配置文件必须是工作目录中的普通文件，不能是符号链接",
        ));
    }
    let root = std::fs::canonicalize(WORK_DIRECTORY).map_err(|error| {
        ApiError::new(
            ApiErrorCode::InternalError,
            format!("无法解析 Core 工作目录：{error}"),
        )
    })?;
    let canonical = std::fs::canonicalize(path).map_err(|error| {
        ApiError::new(
            ApiErrorCode::ConfigNotFound,
            format!("无法解析 v2 配置文件：{error}"),
        )
    })?;
    if !canonical.starts_with(root) {
        return Err(ApiError::new(
            ApiErrorCode::InvalidConfigPath,
            "v2 配置文件必须位于 Core 工作目录",
        ));
    }
    Ok(())
}

fn daemon_instance_id() -> String {
    let started_at = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    format!("{:x}-{:x}", std::process::id(), started_at)
}

#[cfg(test)]
mod controller_tests {
    use super::*;
    use std::path::PathBuf;

    fn envelope(id: &str, revision: u64, reconcile: bool) -> V2ApplyEnvelope {
        V2ApplyEnvelope {
            id: id.into(),
            reconcile,
            manager_instance_id: "manager-test".into(),
            request_id: format!("req-{id}"),
            revision,
            config_path: PathBuf::from("/data/adb/usb_sub/requests/x.json"),
        }
    }

    fn error_code(response: &ApiResponse) -> String {
        let ApiResponse::RawJson(json) = response;
        serde_json::from_str::<serde_json::Value>(json).unwrap()["error"]["code"]
            .as_str()
            .unwrap()
            .to_string()
    }

    #[test]
    fn status_exposes_a_stable_daemon_instance_and_network_snapshot() {
        let controller = UsbController::new(UsbRuntimeConfig::default());
        let status: serde_json::Value = serde_json::from_str(&controller.status_json()).unwrap();
        assert!(status["instanceId"]
            .as_str()
            .is_some_and(|id| !id.is_empty()));
        assert_eq!(status["protocolVersion"], 2);
        assert_eq!(status["generation"], 0);
        assert!(status["observedAt"].as_u64().is_some());
        assert_eq!(status["state"], "android");
        assert_eq!(status["network"]["enabled"], false);
        let second_status: serde_json::Value =
            serde_json::from_str(&controller.status_json()).unwrap();
        assert_eq!(status["instanceId"], second_status["instanceId"]);
        assert!(second_status["observedAt"].as_u64() >= status["observedAt"].as_u64());
    }

    #[test]
    fn replay_returns_cached_response_for_identical_request_id() {
        let mut controller = UsbController::new(UsbRuntimeConfig::default());
        let envelope = envelope("a", 5, false);
        let cached = ApiResponse::RawJson(
            r#"{"v":2,"id":"a","ok":true,"result":{"state":"active"}}"#.into(),
        );
        controller
            .v2_recent_requests
            .push_back((envelope.clone(), cached.clone()));

        // 契约：requestId 命中且载荷一致时必须原样返回缓存，绝不重复执行
        // USB 生命周期转换——即使 revision 校验本应拒绝。
        assert_eq!(controller.v2_apply(envelope), cached);
    }

    #[test]
    fn conflicting_payload_with_same_request_id_is_rejected() {
        let mut controller = UsbController::new(UsbRuntimeConfig::default());
        let original = envelope("b", 5, false);
        controller
            .v2_recent_requests
            .push_back((original.clone(), ApiResponse::RawJson("{}".into())));

        // 同 requestId 但内容不同（此处 revision 不同）：拒绝并要求新请求。
        assert_eq!(
            error_code(&controller.v2_apply(envelope("b", 6, false))),
            "request_conflict"
        );
    }

    #[test]
    fn stale_and_equal_non_reconcile_revisions_are_rejected_before_config_validation() {
        let mut controller = UsbController::new(UsbRuntimeConfig::default());
        controller.v2_manager_revision = Some(("manager-test".into(), 7));

        // 宿主机上 /data/adb/usb_sub 不存在；若错误码不是 stale_revision，
        // 说明请求越过了 revision 门先做了配置校验。
        assert_eq!(
            error_code(&controller.v2_apply(envelope("c", 6, false))),
            "stale_revision"
        );
        assert_eq!(
            error_code(&controller.v2_apply(envelope("d", 7, false))),
            "stale_revision"
        );
    }

    #[test]
    fn equal_revision_reconcile_passes_the_revision_gate() {
        let mut controller = UsbController::new(UsbRuntimeConfig::default());
        controller.v2_manager_revision = Some(("manager-test".into(), 7));

        // 同 revision 仅允许 reconcile 通过门禁；随后在配置校验处失败，
        // 错误必须是 config_not_found 而非 stale_revision。
        assert_eq!(
            error_code(&controller.v2_apply(envelope("e", 7, true))),
            "config_not_found"
        );
    }
}

fn map_start_error(error: UsbError) -> ApiError {
    match error {
        UsbError::RestoreFailed(detail) => ApiError::new(ApiErrorCode::RestoreFailed, detail),
        other => ApiError::new(ApiErrorCode::ApplyFailed, other.to_string()),
    }
}

fn internal_error(error: UsbError) -> ApiError {
    ApiError::new(ApiErrorCode::InternalError, error.to_string())
}

fn v2_error(id: &str, code: &str, stage: &str, message: &str) -> ApiResponse {
    ApiResponse::RawJson(
        serde_json::json!({
            "v": 2,
            "id": id,
            "ok": false,
            "error": {"code": code, "stage": stage, "message": message, "retryable": false}
        })
        .to_string(),
    )
}

#[cfg(unix)]
mod platform {
    use std::fs::{self, File, OpenOptions};
    use std::io::{self, BufRead, BufReader, ErrorKind, Write};
    use std::os::unix::fs::{FileTypeExt, OpenOptionsExt, PermissionsExt};
    use std::os::unix::io::AsRawFd;
    use std::os::unix::net::{UnixListener, UnixStream};
    use std::path::PathBuf;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::{Arc, RwLock};
    use std::thread;

    use crossbeam_channel::{bounded, select, Sender};
    use log::info;
    use signal_hook::consts::{SIGINT, SIGTERM};
    use signal_hook::iterator::Signals;

    use super::*;
    use crate::usb_sub::usb_protocol::{
        parse_v2_request, V2ControlRequest, V2Request, MAX_COMMAND_BYTES,
    };
    use crate::usb_sub::{UsbRecoveryState, DEFAULT_USB_STATE_PATH, LEGACY_USB_STATE_PATH};

    const COMMAND_QUEUE_CAPACITY: usize = 32;

    struct InstanceLock {
        file: File,
    }

    impl InstanceLock {
        fn acquire(path: &Path) -> Result<Self, String> {
            let file = OpenOptions::new()
                .create(true)
                .read(true)
                .write(true)
                .truncate(false)
                .mode(0o600)
                .custom_flags(libc::O_CLOEXEC)
                .open(path)
                .map_err(|error| format!("无法打开实例锁 {}：{error}", path.display()))?;
            let result = unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) };
            if result != 0 {
                return Err(format!(
                    "另一个 HyperUSB Daemon 已持有实例锁 {}：{}",
                    path.display(),
                    io::Error::last_os_error()
                ));
            }
            Ok(Self { file })
        }
    }

    impl Drop for InstanceLock {
        fn drop(&mut self) {
            let _ = unsafe { libc::flock(self.file.as_raw_fd(), libc::LOCK_UN) };
        }
    }

    struct CommandEnvelope {
        request: V2ControlRequest,
        response: Sender<ApiResponse>,
    }

    pub(super) fn run() -> Result<(), String> {
        close_inherited_descriptors();
        ensure_work_directory()?;
        let _lock = InstanceLock::acquire(Path::new(LOCK_PATH))?;
        recover_before_listen()?;
        prepare_socket_path()?;
        let listener = UnixListener::bind(SOCKET_PATH)
            .map_err(|error| format!("无法绑定 Unix Socket {SOCKET_PATH}：{error}"))?;
        fs::set_permissions(SOCKET_PATH, fs::Permissions::from_mode(0o600))
            .map_err(|error| format!("无法设置 Socket 权限：{error}"))?;
        sync_directory(Path::new(WORK_DIRECTORY))?;
        listener
            .set_nonblocking(true)
            .map_err(|error| format!("无法设置非阻塞 listener：{error}"))?;

        let (command_tx, command_rx) = bounded::<CommandEnvelope>(COMMAND_QUEUE_CAPACITY);
        let (shutdown_tx, shutdown_rx) = bounded::<()>(1);
        let shutdown = Arc::new(AtomicBool::new(false));

        let mut signals = Signals::new([SIGINT, SIGTERM])
            .map_err(|error| format!("无法注册退出信号：{error}"))?;
        let signal_handle = signals.handle();
        let signal_shutdown = shutdown_tx.clone();
        let signal_thread = thread::spawn(move || {
            if signals.forever().next().is_some() {
                let _ = signal_shutdown.try_send(());
            }
        });

        let mut controller = UsbController::new(UsbRuntimeConfig::default());
        let snapshot = Arc::new(RwLock::new(controller.read_snapshot()));
        let listener_shutdown = Arc::clone(&shutdown);
        let listener_snapshot = Arc::clone(&snapshot);
        let listener_jobs = controller.jobs.clone();
        let listener_thread = thread::spawn(move || {
            listener_loop(
                listener,
                command_tx,
                listener_shutdown,
                listener_snapshot,
                listener_jobs,
            )
        });

        info!("HyperUSB Daemon listening at {SOCKET_PATH}");
        loop {
            select! {
                recv(shutdown_rx) -> _ => break,
                recv(command_rx) -> message => match message {
                    Ok(envelope) => {
                        let response = controller.execute_v2(envelope.request);
                        if let Ok(mut current) = snapshot.write() {
                            *current = controller.read_snapshot();
                        }
                        let _ = envelope.response.send(response);
                    }
                    Err(_) => break,
                }
            }
        }

        shutdown.store(true, Ordering::Release);
        controller.shutdown();
        signal_handle.close();
        let _ = signal_thread.join();
        let _ = listener_thread.join();
        remove_socket()?;
        info!("HyperUSB Daemon stopped");
        Ok(())
    }

    /// Android root helpers may fork directly from the Flutter process. The
    /// daemon must not retain its graphics buffers, sockets, or app cache file
    /// descriptors for its entire lifetime. Standard streams are intentionally
    /// preserved because deployment redirects them to the daemon log.
    fn close_inherited_descriptors() {
        let descriptors = match fs::read_dir("/proc/self/fd") {
            Ok(entries) => entries
                .filter_map(Result::ok)
                .filter_map(|entry| entry.file_name().to_string_lossy().parse::<i32>().ok())
                .filter(|descriptor| *descriptor > libc::STDERR_FILENO)
                .collect::<Vec<_>>(),
            Err(error) => {
                warn!("Unable to enumerate inherited descriptors: {error}");
                return;
            }
        };
        for descriptor in descriptors {
            let result = unsafe { libc::close(descriptor) };
            if result != 0 {
                let error = io::Error::last_os_error();
                if error.raw_os_error() != Some(libc::EBADF) {
                    warn!("Unable to close inherited descriptor {descriptor}: {error}");
                }
            }
        }
    }

    pub(super) fn restore() -> Result<(), String> {
        ensure_work_directory()?;
        let _lock = InstanceLock::acquire(Path::new(LOCK_PATH))?;
        restore_pending_state()?;
        Ok(())
    }

    fn listener_loop(
        listener: UnixListener,
        command_tx: Sender<CommandEnvelope>,
        shutdown: Arc<AtomicBool>,
        snapshot: Arc<RwLock<CoreReadSnapshot>>,
        jobs: HidJobManager,
    ) {
        while !shutdown.load(Ordering::Acquire) {
            let mut descriptor = libc::pollfd {
                fd: listener.as_raw_fd(),
                events: libc::POLLIN,
                revents: 0,
            };
            // poll blocks without periodic CPU wakeups while still bounding
            // shutdown latency to 250ms.
            let ready = unsafe { libc::poll(&mut descriptor, 1, 250) };
            if ready == 0 {
                continue;
            }
            if ready < 0 {
                let error = io::Error::last_os_error();
                if error.kind() != ErrorKind::Interrupted {
                    warn!("Unix listener poll failed: {error}");
                }
                continue;
            }
            if descriptor.revents & libc::POLLIN == 0 {
                continue;
            }
            loop {
                match listener.accept() {
                    Ok((stream, _)) => {
                        let client_tx = command_tx.clone();
                        let client_shutdown = Arc::clone(&shutdown);
                        let client_snapshot = Arc::clone(&snapshot);
                        let client_jobs = jobs.clone();
                        thread::spawn(move || {
                            handle_client(
                                stream,
                                client_tx,
                                client_shutdown,
                                client_snapshot,
                                client_jobs,
                            )
                        });
                    }
                    Err(error) if error.kind() == ErrorKind::WouldBlock => break,
                    Err(error) => {
                        warn!("Unix accept failed: {error}");
                        break;
                    }
                }
            }
        }
    }

    fn handle_client(
        stream: UnixStream,
        command_tx: Sender<CommandEnvelope>,
        shutdown: Arc<AtomicBool>,
        snapshot: Arc<RwLock<CoreReadSnapshot>>,
        jobs: HidJobManager,
    ) {
        let read_stream = match stream.try_clone() {
            Ok(stream) => stream,
            Err(error) => {
                warn!("Unable to clone Unix client stream: {error}");
                return;
            }
        };
        let mut reader = BufReader::with_capacity(1024, read_stream);
        let mut writer = stream;
        while !shutdown.load(Ordering::Acquire) {
            let response = match read_bounded_line(&mut reader) {
                Ok(BoundedLine::Eof) => return,
                Ok(BoundedLine::TooLong) => v2_error(
                    "",
                    ApiErrorCode::InvalidCommand.as_str(),
                    "reading",
                    "请求超过最大长度",
                ),
                Ok(BoundedLine::Line(bytes)) => match std::str::from_utf8(&bytes) {
                    Ok(line) if line.trim_start().starts_with('{') => {
                        match parse_v2_request(line) {
                            Ok(request)
                                if matches!(request.method.as_str(), "apply" | "reconcile") =>
                            {
                                match request.into_apply() {
                                    Ok(envelope) => match dispatch_control(
                                        &command_tx,
                                        V2ControlRequest::V2Apply(envelope),
                                    ) {
                                        Some(response) => response,
                                        None => return,
                                    },
                                    Err(error) => v2_error(
                                        "",
                                        error.code.as_str(),
                                        "validating",
                                        &error.detail,
                                    ),
                                }
                            }
                            Ok(request) if request.method == "job.start" => {
                                let id = request.id.clone();
                                match request.into_hid_job_start() {
                                    Ok(envelope) => match dispatch_control(
                                        &command_tx,
                                        V2ControlRequest::V2HidJobStart(envelope),
                                    ) {
                                        Some(response) => response,
                                        None => return,
                                    },
                                    Err(error) => v2_error(
                                        &id,
                                        error.code.as_str(),
                                        "validating",
                                        &error.detail,
                                    ),
                                }
                            }
                            Ok(request) if request.method == "probe_image" => {
                                v2_probe_image_response(request)
                            }
                            Ok(request)
                                if matches!(
                                    request.method.as_str(),
                                    "job.status" | "job.cancel"
                                ) =>
                            {
                                v2_hid_job_response(request, &jobs)
                            }
                            Ok(request) => v2_read_only_response(request, &snapshot),
                            Err(error) => {
                                v2_error("", error.code.as_str(), "parsing", &error.detail)
                            }
                        }
                    }
                    Ok(_) => v2_error(
                        "",
                        ApiErrorCode::InvalidCommand.as_str(),
                        "parsing",
                        "仅接受 v2 JSON 请求",
                    ),
                    Err(error) => {
                        warn!("API request is not UTF-8: {error}");
                        v2_error(
                            "",
                            ApiErrorCode::InvalidCommand.as_str(),
                            "parsing",
                            "请求必须是 UTF-8 JSON",
                        )
                    }
                },
                Err(error) => {
                    warn!("Unix client read failed: {error}");
                    return;
                }
            };
            if writer.write_all(response.encode().as_bytes()).is_err() {
                return;
            }
        }
    }

    fn dispatch_control(
        command_tx: &Sender<CommandEnvelope>,
        request: V2ControlRequest,
    ) -> Option<ApiResponse> {
        let (response_tx, response_rx) = bounded(1);
        command_tx
            .send(CommandEnvelope {
                request,
                response: response_tx,
            })
            .ok()?;
        response_rx.recv().ok()
    }

    fn v2_read_only_response(
        request: V2Request,
        snapshot: &RwLock<CoreReadSnapshot>,
    ) -> ApiResponse {
        let result = match request.method.as_str() {
            "hello" | "status" => match snapshot.read() {
                Ok(current) => serde_json::from_str::<serde_json::Value>(&current.status)
                    .unwrap_or(serde_json::Value::Null),
                Err(_) => {
                    return ApiResponse::RawJson(
                        serde_json::json!({
                            "v": 2, "id": request.id, "ok": false,
                            "error": {"code": "internal_error", "stage": "snapshot", "message": "Core snapshot lock poisoned", "retryable": true}
                        })
                        .to_string(),
                    )
                }
            },
            "request.status" => {
                let Some(request_id) = request
                    .params
                    .get("requestId")
                    .and_then(serde_json::Value::as_str)
                    .filter(|value| !value.is_empty())
                else {
                    return v2_error(
                        &request.id,
                        "invalid_command",
                        "validating",
                        "request.status 缺少 requestId",
                    );
                };
                match snapshot.read() {
                    Ok(current) => match current
                        .completed_requests
                        .iter()
                        .find(|(completed_id, _, _)| completed_id == request_id)
                    {
                        Some((completed_id, revision, response)) => serde_json::json!({
                            "requestId": completed_id,
                            "revision": revision,
                            "state": "completed",
                            "response": response,
                        }),
                        None => serde_json::json!({
                            "requestId": request_id,
                            "state": "unknown",
                        }),
                    },
                    Err(_) => {
                        return v2_error(
                            &request.id,
                            "internal_error",
                            "snapshot",
                            "Core snapshot lock poisoned",
                        )
                    }
                }
            }
            _ => {
                return ApiResponse::RawJson(
                    serde_json::json!({
                        "v": 2, "id": request.id, "ok": false,
                        "error": {"code": "unsupported_method", "stage": "routing", "message": "v2 control method is not available yet", "retryable": false}
                    })
                    .to_string(),
                )
            }
        };
        ApiResponse::RawJson(
            serde_json::json!({"v": 2, "id": request.id, "ok": true, "result": result}).to_string(),
        )
    }

    fn v2_hid_job_response(request: V2Request, jobs: &HidJobManager) -> ApiResponse {
        let Some(job_id) = request
            .params
            .get("jobId")
            .and_then(serde_json::Value::as_str)
            .filter(|value| !value.is_empty())
        else {
            return v2_error(
                &request.id,
                "invalid_command",
                "validating",
                "HID Job 请求缺少 jobId",
            );
        };
        let result = match request.method.as_str() {
            "job.status" => jobs.status_json(job_id),
            "job.cancel" => jobs.cancel_json(job_id),
            _ => unreachable!("caller filters HID job methods"),
        };
        ApiResponse::RawJson(
            serde_json::json!({"v": 2, "id": request.id, "ok": true, "result": result}).to_string(),
        )
    }

    fn v2_probe_image_response(request: V2Request) -> ApiResponse {
        let id = request.id.clone();
        let result = match request.into_probe_image() {
            Ok(crate::usb_sub::usb_protocol::V2ProbeImageEnvelope { path, .. }) => {
                UsbController::probe_image(&path)
            }
            Err(error) => Err(error),
        };
        match result {
            Ok(result) => ApiResponse::RawJson(
                serde_json::json!({"v": 2, "id": id, "ok": true, "result": result}).to_string(),
            ),
            Err(error) => v2_error(&id, error.code.as_str(), "probing", &error.detail),
        }
    }

    enum BoundedLine {
        Eof,
        Line(Vec<u8>),
        TooLong,
    }

    fn read_bounded_line(reader: &mut impl BufRead) -> io::Result<BoundedLine> {
        let mut line = Vec::with_capacity(256);
        let mut too_long = false;
        loop {
            let available = reader.fill_buf()?;
            if available.is_empty() {
                return if too_long {
                    Ok(BoundedLine::TooLong)
                } else if line.is_empty() {
                    Ok(BoundedLine::Eof)
                } else {
                    Ok(BoundedLine::Line(line))
                };
            }
            let newline = available.iter().position(|byte| *byte == b'\n');
            let content_length = newline.unwrap_or(available.len());
            if !too_long {
                if line.len() + content_length > MAX_COMMAND_BYTES {
                    too_long = true;
                    line.clear();
                } else {
                    line.extend_from_slice(&available[..content_length]);
                }
            }
            let consumed = content_length + usize::from(newline.is_some());
            reader.consume(consumed);
            if newline.is_some() {
                if too_long {
                    return Ok(BoundedLine::TooLong);
                }
                if line.last() == Some(&b'\r') {
                    line.pop();
                }
                return Ok(BoundedLine::Line(line));
            }
        }
    }

    fn ensure_work_directory() -> Result<(), String> {
        let path = Path::new(WORK_DIRECTORY);
        if !path.exists() {
            fs::create_dir_all(path)
                .map_err(|error| format!("无法创建工作目录 {}：{error}", path.display()))?;
        }
        if !path.is_dir() {
            return Err(format!("工作路径不是目录：{}", path.display()));
        }
        fs::set_permissions(path, fs::Permissions::from_mode(0o700))
            .map_err(|error| format!("无法设置工作目录权限：{error}"))?;
        Ok(())
    }

    fn recover_before_listen() -> Result<(), String> {
        restore_pending_state()?;
        Ok(())
    }

    #[derive(Debug, PartialEq, Eq)]
    struct RecoverySelection {
        path: PathBuf,
        stale_legacy: Option<PathBuf>,
    }

    fn restore_pending_state() -> Result<bool, String> {
        let Some(selection) = select_recovery_path()? else {
            info!("No pending USB recovery state");
            return Ok(false);
        };
        info!("Recovering Android USB from {}", selection.path.display());
        restore_from_path(&selection.path)?;
        if let Some(stale_legacy) = selection.stale_legacy {
            if let Err(error) = UsbRecoveryState::clear(&stale_legacy) {
                warn!(
                    "Unable to remove stale legacy recovery state {}: {error}",
                    stale_legacy.display()
                );
            }
        }
        Ok(true)
    }

    fn restore_from_path(path: &Path) -> Result<(), String> {
        let runtime = UsbRuntimeConfig {
            recovery_state_path: path.to_owned(),
            ..UsbRuntimeConfig::default()
        };
        UsbSession::restore_persisted(runtime).map_err(|error| error.to_string())
    }

    fn select_recovery_path() -> Result<Option<RecoverySelection>, String> {
        select_recovery_paths(
            Path::new(DEFAULT_USB_STATE_PATH),
            Path::new(LEGACY_USB_STATE_PATH),
        )
    }

    fn select_recovery_paths(
        canonical: &Path,
        legacy: &Path,
    ) -> Result<Option<RecoverySelection>, String> {
        let canonical_state = UsbRecoveryState::load(canonical)
            .map_err(|error| format!("无法读取 canonical recovery state：{error}"))?;
        if canonical_state.is_some() {
            let legacy_exists = match fs::symlink_metadata(legacy) {
                Ok(_) => true,
                Err(error) if error.kind() == ErrorKind::NotFound => false,
                Err(error) => return Err(format!("无法检查 legacy recovery state：{error}")),
            };
            if legacy_exists {
                warn!(
                    "Canonical and legacy recovery states both exist; using canonical: {}; stale legacy: {}",
                    canonical.display(),
                    legacy.display()
                );
            }
            return Ok(Some(RecoverySelection {
                path: canonical.to_owned(),
                stale_legacy: legacy_exists.then(|| legacy.to_owned()),
            }));
        }

        let legacy_state = UsbRecoveryState::load(legacy)
            .map_err(|error| format!("无法读取 legacy recovery state：{error}"))?;
        if legacy_state.is_some() {
            Ok(Some(RecoverySelection {
                path: legacy.to_owned(),
                stale_legacy: None,
            }))
        } else {
            Ok(None)
        }
    }

    fn prepare_socket_path() -> Result<(), String> {
        let path = Path::new(SOCKET_PATH);
        match fs::symlink_metadata(path) {
            Ok(metadata) if metadata.file_type().is_dir() => Err(format!(
                "Socket 路径被目录占用，拒绝删除：{}",
                path.display()
            )),
            Ok(_) => {
                fs::remove_file(path)
                    .map_err(|error| format!("无法删除陈旧 Socket 路径：{error}"))?;
                sync_directory(Path::new(WORK_DIRECTORY))
            }
            Err(error) if error.kind() == ErrorKind::NotFound => Ok(()),
            Err(error) => Err(format!("无法检查 Socket 路径：{error}")),
        }
    }

    fn remove_socket() -> Result<(), String> {
        match fs::symlink_metadata(SOCKET_PATH) {
            Ok(metadata) if metadata.file_type().is_socket() => {
                fs::remove_file(SOCKET_PATH)
                    .map_err(|error| format!("无法删除 Unix Socket：{error}"))?;
                sync_directory(Path::new(WORK_DIRECTORY))
            }
            Ok(_) => Err("退出时 Socket 路径已被替换，拒绝删除".into()),
            Err(error) if error.kind() == ErrorKind::NotFound => Ok(()),
            Err(error) => Err(format!("无法检查退出 Socket：{error}")),
        }
    }

    fn sync_directory(path: &Path) -> Result<(), String> {
        File::open(path)
            .and_then(|directory| directory.sync_all())
            .map_err(|error| format!("无法同步目录 {}：{error}", path.display()))
    }

    #[cfg(test)]
    mod tests {
        use super::*;
        use std::io::Cursor;

        #[test]
        fn bounded_reader_recovers_after_oversized_line() {
            let mut bytes = vec![b'A'; MAX_COMMAND_BYTES + 1];
            bytes.extend_from_slice(b"\nboot_key enter\r\n");
            let mut reader = BufReader::new(Cursor::new(bytes));
            assert!(matches!(
                read_bounded_line(&mut reader).unwrap(),
                BoundedLine::TooLong
            ));
            match read_bounded_line(&mut reader).unwrap() {
                BoundedLine::Line(line) => assert_eq!(line, b"boot_key enter"),
                _ => panic!("expected second line"),
            }
        }

        #[test]
        fn recovery_selection_prefers_canonical_and_marks_legacy_stale() {
            let root = std::env::temp_dir().join(format!(
                "hyperusb-recovery-selection-{}-{:?}",
                std::process::id(),
                std::thread::current().id()
            ));
            fs::create_dir_all(&root).unwrap();
            let canonical = root.join("canonical.json");
            let legacy = root.join("legacy.json");
            let state = UsbRecoveryState {
                original_usb_config: "adb".into(),
                sys_adb_disabled: None,
                vendor_adb_disabled: None,
            };
            state.persist_atomically(&canonical).unwrap();
            state.persist_atomically(&legacy).unwrap();
            assert_eq!(
                select_recovery_paths(&canonical, &legacy).unwrap(),
                Some(RecoverySelection {
                    path: canonical.clone(),
                    stale_legacy: Some(legacy.clone()),
                })
            );
            let _ = fs::remove_dir_all(root);
        }
    }
}

#[cfg(not(unix))]
mod platform {
    pub(super) fn run() -> Result<(), String> {
        Err("Unix Socket Daemon 仅支持 Android/Linux".into())
    }

    pub(super) fn restore() -> Result<(), String> {
        Err("USB restore 仅支持 Android/Linux".into())
    }
}
