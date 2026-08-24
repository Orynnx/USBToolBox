//! Unix Socket 的稳定文本协议。

use std::fmt;
use std::path::PathBuf;

use serde::Deserialize;

use crate::usb_sub::{Key, KeyChord, Modifiers};

pub const MAX_COMMAND_BYTES: usize = 8 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ApiErrorCode {
    InvalidCommand,
    InvalidConfigPath,
    ConfigNotFound,
    InvalidConfig,
    InvalidVid,
    InvalidPid,
    InvalidDeviceVersion,
    ImageNotFound,
    ImageNotFile,
    DuplicateBackingFile,
    NotStarted,
    BootDisabled,
    ApplyFailed,
    RestoreFailed,
    InternalError,
}

impl ApiErrorCode {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::InvalidCommand => "invalid_command",
            Self::InvalidConfigPath => "invalid_config_path",
            Self::ConfigNotFound => "config_not_found",
            Self::InvalidConfig => "invalid_config",
            Self::InvalidVid => "invalid_vid",
            Self::InvalidPid => "invalid_pid",
            Self::InvalidDeviceVersion => "invalid_device_version",
            Self::ImageNotFound => "image_not_found",
            Self::ImageNotFile => "image_not_file",
            Self::DuplicateBackingFile => "duplicate_backing_file",
            Self::NotStarted => "not_started",
            Self::BootDisabled => "boot_disabled",
            Self::ApplyFailed => "apply_failed",
            Self::RestoreFailed => "restore_failed",
            Self::InternalError => "internal_error",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ApiError {
    pub code: ApiErrorCode,
    pub detail: String,
}

impl ApiError {
    pub fn new(code: ApiErrorCode, detail: impl Into<String>) -> Self {
        Self {
            code,
            detail: detail.into(),
        }
    }
}

impl fmt::Display for ApiError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(formatter, "{}: {}", self.code.as_str(), self.detail)
    }
}

impl std::error::Error for ApiError {}

pub type ApiResult<T> = Result<T, ApiError>;

/// The only mutable requests accepted by the v2 control plane.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum V2ControlRequest {
    V2Apply(V2ApplyEnvelope),
    V2HidJobStart(V2HidJobStartEnvelope),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ApiResponse {
    RawJson(String),
}

impl ApiResponse {
    pub fn encode(self) -> String {
        match self {
            Self::RawJson(json) => format!("{json}\n"),
        }
    }
}

/// One-line v2 JSON envelope. v2 is deliberately separate from the legacy
/// text parser so new control-plane capabilities never grow the old protocol.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct V2Request {
    pub v: u8,
    pub id: String,
    pub method: String,
    #[serde(default)]
    pub params: serde_json::Value,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct V2ApplyEnvelope {
    pub id: String,
    pub reconcile: bool,
    pub manager_instance_id: String,
    pub request_id: String,
    pub revision: u64,
    pub config_path: PathBuf,
}

/// v2 数据面请求。strokes 保持为语义键名，Core 仍复用既有严格 chord
/// 解析器，而不是让 Manager 直接构造 HID report。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct V2HidJobStartEnvelope {
    pub id: String,
    pub core_instance_id: String,
    pub generation: u64,
    pub strokes: Vec<KeyChord>,
    pub interval_ms: u16,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct V2ProbeImageEnvelope {
    pub id: String,
    pub path: PathBuf,
}

pub fn parse_v2_request(line: &str) -> ApiResult<V2Request> {
    let request: V2Request = serde_json::from_str(line).map_err(|error| {
        ApiError::new(
            ApiErrorCode::InvalidCommand,
            format!("v2 JSON 无效：{error}"),
        )
    })?;
    if request.v != 2 || request.id.is_empty() || request.method.is_empty() {
        return Err(ApiError::new(
            ApiErrorCode::InvalidCommand,
            "v2 请求必须包含 v=2、非空 id 和 method",
        ));
    }
    Ok(request)
}

impl V2Request {
    pub fn into_apply(self) -> ApiResult<V2ApplyEnvelope> {
        if self.method != "apply" && self.method != "reconcile" {
            return Err(ApiError::new(
                ApiErrorCode::InvalidCommand,
                "不是 v2 apply/reconcile 请求",
            ));
        }
        let object = self.params.as_object().ok_or_else(|| {
            ApiError::new(ApiErrorCode::InvalidCommand, "v2 apply params 必须是对象")
        })?;
        let required_string = |name: &str| -> ApiResult<String> {
            object
                .get(name)
                .and_then(serde_json::Value::as_str)
                .filter(|value| !value.is_empty())
                .map(str::to_owned)
                .ok_or_else(|| {
                    ApiError::new(
                        ApiErrorCode::InvalidCommand,
                        format!("v2 apply 缺少 {name}"),
                    )
                })
        };
        let manager_instance_id = required_string("managerInstanceId")?;
        let request_id = required_string("requestId")?;
        let config_path = required_string("configPath")?;
        if !config_path.starts_with('/') {
            return Err(ApiError::new(
                ApiErrorCode::InvalidConfigPath,
                "v2 apply configPath 必须是绝对路径",
            ));
        }
        let revision = object
            .get("revision")
            .and_then(serde_json::Value::as_u64)
            .ok_or_else(|| ApiError::new(ApiErrorCode::InvalidCommand, "v2 apply 缺少 revision"))?;
        let reconcile = self.method == "reconcile";
        Ok(V2ApplyEnvelope {
            id: self.id,
            reconcile,
            manager_instance_id,
            request_id,
            revision,
            config_path: PathBuf::from(config_path),
        })
    }

    pub fn into_probe_image(self) -> ApiResult<V2ProbeImageEnvelope> {
        if self.method != "probe_image" {
            return Err(ApiError::new(
                ApiErrorCode::InvalidCommand,
                "不是 v2 probe_image 请求",
            ));
        }
        let path = self
            .params
            .get("path")
            .and_then(serde_json::Value::as_str)
            .filter(|value| !value.is_empty() && value.starts_with('/'))
            .map(PathBuf::from)
            .ok_or_else(|| {
                ApiError::new(ApiErrorCode::InvalidConfigPath, "probe_image 需要绝对 path")
            })?;
        Ok(V2ProbeImageEnvelope { id: self.id, path })
    }

    pub fn into_hid_job_start(self) -> ApiResult<V2HidJobStartEnvelope> {
        if self.method != "job.start" {
            return Err(ApiError::new(
                ApiErrorCode::InvalidCommand,
                "不是 v2 job.start 请求",
            ));
        }
        let object = self.params.as_object().ok_or_else(|| {
            ApiError::new(ApiErrorCode::InvalidCommand, "job.start params 必须是对象")
        })?;
        if object.get("type").and_then(serde_json::Value::as_str) != Some("hid_batch") {
            return Err(ApiError::new(
                ApiErrorCode::InvalidCommand,
                "当前仅支持 type=hid_batch",
            ));
        }
        let token = object
            .get("sessionToken")
            .and_then(serde_json::Value::as_object)
            .ok_or_else(|| {
                ApiError::new(ApiErrorCode::InvalidCommand, "job.start 缺少 sessionToken")
            })?;
        let core_instance_id = token
            .get("coreInstanceId")
            .and_then(serde_json::Value::as_str)
            .filter(|value| !value.is_empty())
            .map(str::to_owned)
            .ok_or_else(|| {
                ApiError::new(
                    ApiErrorCode::InvalidCommand,
                    "sessionToken 缺少 coreInstanceId",
                )
            })?;
        let generation = token
            .get("generation")
            .and_then(serde_json::Value::as_u64)
            .ok_or_else(|| {
                ApiError::new(ApiErrorCode::InvalidCommand, "sessionToken 缺少 generation")
            })?;
        let strokes = object
            .get("strokes")
            .and_then(serde_json::Value::as_array)
            .ok_or_else(|| ApiError::new(ApiErrorCode::InvalidCommand, "job.start 缺少 strokes"))?
            .iter()
            .map(|value| {
                value
                    .as_str()
                    .ok_or_else(|| {
                        ApiError::new(ApiErrorCode::InvalidCommand, "stroke 必须是字符串")
                    })
                    .and_then(parse_boot_key)
            })
            .collect::<ApiResult<Vec<_>>>()?;
        if strokes.is_empty() || strokes.len() > 128 {
            return Err(ApiError::new(
                ApiErrorCode::InvalidCommand,
                "job.start strokes 必须包含 1 到 128 项",
            ));
        }
        let interval_ms = object
            .get("intervalMs")
            .and_then(serde_json::Value::as_u64)
            .unwrap_or(0);
        if interval_ms > 1000 {
            return Err(ApiError::new(
                ApiErrorCode::InvalidCommand,
                "job.start intervalMs 必须是 0 到 1000",
            ));
        }
        Ok(V2HidJobStartEnvelope {
            id: self.id,
            core_instance_id,
            generation,
            strokes,
            interval_ms: interval_ms as u16,
        })
    }
}

fn parse_boot_key(arguments: &str) -> ApiResult<KeyChord> {
    let tokens = arguments.split_ascii_whitespace().collect::<Vec<_>>();
    if tokens.is_empty() {
        return Err(ApiError::new(
            ApiErrorCode::InvalidCommand,
            "HID stroke 不能为空",
        ));
    }
    let mut modifiers = Modifiers::NONE;
    let mut key = None;
    for name in tokens {
        if let Some(modifier) = parse_modifier(name) {
            modifiers |= modifier;
        } else if let Some(normal_key) = parse_key(name) {
            if key.replace(normal_key).is_some() {
                return Err(ApiError::new(
                    ApiErrorCode::InvalidCommand,
                    "HID stroke 只能包含最多一个普通按键",
                ));
            }
        } else {
            return Err(ApiError::new(
                ApiErrorCode::InvalidCommand,
                format!("不支持的按键或修饰键：{name}"),
            ));
        }
    }
    if modifiers == Modifiers::NONE && key.is_none() {
        return Err(ApiError::new(
            ApiErrorCode::InvalidCommand,
            "HID stroke 必须至少包含一个修饰键或普通按键",
        ));
    }
    let keys = key.into_iter().collect::<Vec<_>>();
    KeyChord::new(modifiers, keys)
        .map_err(|error| ApiError::new(ApiErrorCode::InvalidCommand, error.to_string()))
}

fn parse_modifier(name: &str) -> Option<Modifiers> {
    if name.eq_ignore_ascii_case("CTRL") || name.eq_ignore_ascii_case("LCTRL") {
        Some(Modifiers::LEFT_CTRL)
    } else if name.eq_ignore_ascii_case("SHIFT") || name.eq_ignore_ascii_case("LSHIFT") {
        Some(Modifiers::LEFT_SHIFT)
    } else if name.eq_ignore_ascii_case("ALT") || name.eq_ignore_ascii_case("LALT") {
        Some(Modifiers::LEFT_ALT)
    } else if name.eq_ignore_ascii_case("GUI") || name.eq_ignore_ascii_case("LGUI") {
        Some(Modifiers::LEFT_GUI)
    } else if name.eq_ignore_ascii_case("RCTRL") {
        Some(Modifiers::RIGHT_CTRL)
    } else if name.eq_ignore_ascii_case("RSHIFT") {
        Some(Modifiers::RIGHT_SHIFT)
    } else if name.eq_ignore_ascii_case("RALT") {
        Some(Modifiers::RIGHT_ALT)
    } else if name.eq_ignore_ascii_case("RGUI") {
        Some(Modifiers::RIGHT_GUI)
    } else {
        None
    }
}

fn parse_key(name: &str) -> Option<Key> {
    let name = name.to_ascii_uppercase();
    let key = match name.as_str() {
        "A" => Key::A,
        "B" => Key::B,
        "C" => Key::C,
        "D" => Key::D,
        "E" => Key::E,
        "F" => Key::F,
        "G" => Key::G,
        "H" => Key::H,
        "I" => Key::I,
        "J" => Key::J,
        "K" => Key::K,
        "L" => Key::L,
        "M" => Key::M,
        "N" => Key::N,
        "O" => Key::O,
        "P" => Key::P,
        "Q" => Key::Q,
        "R" => Key::R,
        "S" => Key::S,
        "T" => Key::T,
        "U" => Key::U,
        "V" => Key::V,
        "W" => Key::W,
        "X" => Key::X,
        "Y" => Key::Y,
        "Z" => Key::Z,
        "1" => Key::Digit1,
        "2" => Key::Digit2,
        "3" => Key::Digit3,
        "4" => Key::Digit4,
        "5" => Key::Digit5,
        "6" => Key::Digit6,
        "7" => Key::Digit7,
        "8" => Key::Digit8,
        "9" => Key::Digit9,
        "0" => Key::Digit0,
        "ENTER" => Key::Enter,
        "ESC" | "ESCAPE" => Key::Escape,
        "BACKSPACE" => Key::Backspace,
        "TAB" => Key::Tab,
        "SPACE" => Key::Space,
        "MINUS" | "-" => Key::Minus,
        "EQUAL" | "=" => Key::Equal,
        "LEFTBRACKET" | "[" => Key::LeftBracket,
        "RIGHTBRACKET" | "]" => Key::RightBracket,
        "BACKSLASH" | "\\" => Key::Backslash,
        "SEMICOLON" | ";" => Key::Semicolon,
        "QUOTE" | "'" => Key::Quote,
        "GRAVE" | "`" => Key::Grave,
        "COMMA" | "," => Key::Comma,
        "DOT" | "." => Key::Dot,
        "SLASH" | "/" => Key::Slash,
        "CAPSLOCK" | "CAPS" => Key::CapsLock,
        "PRINTSCREEN" | "PRTSC" => Key::PrintScreen,
        "SCROLLLOCK" | "SCRLK" => Key::ScrollLock,
        "PAUSE" => Key::Pause,
        "INSERT" | "INS" => Key::Insert,
        "HOME" => Key::Home,
        "PAGEUP" | "PGUP" => Key::PageUp,
        "DELETE" | "DEL" => Key::Delete,
        "END" => Key::End,
        "PAGEDOWN" | "PGDN" => Key::PageDown,
        "RIGHT" => Key::ArrowRight,
        "LEFT" => Key::ArrowLeft,
        "DOWN" => Key::ArrowDown,
        "UP" => Key::ArrowUp,
        "MENU" | "APPLICATION" | "APP" => Key::Menu,
        "F1" => Key::F1,
        "F2" => Key::F2,
        "F3" => Key::F3,
        "F4" => Key::F4,
        "F5" => Key::F5,
        "F6" => Key::F6,
        "F7" => Key::F7,
        "F8" => Key::F8,
        "F9" => Key::F9,
        "F10" => Key::F10,
        "F11" => Key::F11,
        "F12" => Key::F12,
        _ => return None,
    };
    Some(key)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn v2_request_requires_a_version_id_and_method() {
        let request =
            parse_v2_request(r#"{"v":2,"id":"status-1","method":"status","params":{}}"#).unwrap();
        assert_eq!(request.method, "status");
        assert_eq!(request.id, "status-1");
        assert_eq!(
            parse_v2_request(r#"{"v":1,"id":"status-1","method":"status"}"#)
                .unwrap_err()
                .code,
            ApiErrorCode::InvalidCommand
        );
        assert_eq!(
            parse_v2_request(r#"{"v":2,"id":"","method":"status"}"#)
                .unwrap_err()
                .code,
            ApiErrorCode::InvalidCommand
        );
    }

    #[test]
    fn v2_apply_envelope_requires_monotonic_identity_fields_and_absolute_config() {
        let request = parse_v2_request(
            r#"{"v":2,"id":"op-1","method":"apply","params":{"managerInstanceId":"manager-1","requestId":"request-1","revision":42,"configPath":"/data/adb/usb_sub/request.json"}}"#,
        )
        .unwrap()
        .into_apply()
        .unwrap();
        assert_eq!(request.revision, 42);
        assert_eq!(
            request.config_path,
            PathBuf::from("/data/adb/usb_sub/request.json")
        );

        let invalid = parse_v2_request(
            r#"{"v":2,"id":"op-1","method":"apply","params":{"managerInstanceId":"manager-1","requestId":"request-1","revision":42,"configPath":"relative.json"}}"#,
        )
        .unwrap()
        .into_apply()
        .unwrap_err();
        assert_eq!(invalid.code, ApiErrorCode::InvalidConfigPath);

        let reconcile = parse_v2_request(
            r#"{"v":2,"id":"reconcile-1","method":"reconcile","params":{"managerInstanceId":"manager-1","requestId":"request-2","revision":43,"configPath":"/data/adb/usb_sub/request.json"}}"#,
        )
        .unwrap()
        .into_apply()
        .unwrap();
        assert_eq!(reconcile.revision, 43);
        assert!(reconcile.reconcile);
    }

    #[test]
    fn v2_probe_image_requires_an_absolute_path() {
        let probe = parse_v2_request(
            r#"{"v":2,"id":"probe-1","method":"probe_image","params":{"path":"/data/local/tmp/disk image.img"}}"#,
        )
        .unwrap()
        .into_probe_image()
        .unwrap();
        assert_eq!(probe.path, PathBuf::from("/data/local/tmp/disk image.img"));

        let error = parse_v2_request(
            r#"{"v":2,"id":"probe-1","method":"probe_image","params":{"path":"relative.img"}}"#,
        )
        .unwrap()
        .into_probe_image()
        .unwrap_err();
        assert_eq!(error.code, ApiErrorCode::InvalidConfigPath);
    }

    #[test]
    fn v2_hid_job_requires_a_current_session_token_and_strokes() {
        let job = parse_v2_request(
            r#"{"v":2,"id":"job-1","method":"job.start","params":{"type":"hid_batch","sessionToken":{"coreInstanceId":"core-1","generation":3},"strokes":["SHIFT A","B"],"intervalMs":20}}"#,
        )
        .unwrap()
        .into_hid_job_start()
        .unwrap();
        assert_eq!(job.core_instance_id, "core-1");
        assert_eq!(job.generation, 3);
        assert_eq!(job.strokes.len(), 2);
        assert_eq!(job.interval_ms, 20);

        assert!(parse_v2_request(
            r#"{"v":2,"id":"job-1","method":"job.start","params":{"type":"hid_batch","strokes":[]}}"#,
        )
        .unwrap()
        .into_hid_job_start()
        .is_err());
    }

    #[test]
    fn v2_hid_chords_preserve_explicit_right_modifiers() {
        let left = parse_v2_request(
            r#"{"v":2,"id":"left","method":"job.start","params":{"type":"hid_batch","sessionToken":{"coreInstanceId":"core-1","generation":3},"strokes":["CTRL A"]}}"#,
        )
        .unwrap()
        .into_hid_job_start()
        .unwrap();
        let right = parse_v2_request(
            r#"{"v":2,"id":"right","method":"job.start","params":{"type":"hid_batch","sessionToken":{"coreInstanceId":"core-1","generation":3},"strokes":["RCTRL A"]}}"#,
        )
        .unwrap()
        .into_hid_job_start()
        .unwrap();
        assert_eq!(left.strokes[0].modifiers, Modifiers::LEFT_CTRL);
        assert_eq!(right.strokes[0].modifiers, Modifiers::RIGHT_CTRL);
    }
}
