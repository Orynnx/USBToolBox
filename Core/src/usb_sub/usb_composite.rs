//! 持久 Composite Gadget 与完整 USB 会话。
//!
//! [`UsbComposite`] 只管理 HyperUSB 自己的 Gadget；[`UsbSession`] 再把 Android 系统 USB
//! 所有权、UDC 绑定和失败恢复组合成一个不可拆开的生命周期。调用方无需手工拼接
//! `setprop`、ConfigFS 与清理步骤。

use std::path::PathBuf;
use std::time::Duration;

use log::{debug, info, warn};

use crate::usb_sub::usb_gadget::{
    discover_udc, restore_android_usb_from_state, AndroidUsbLease, UsbGadgetController,
};
use crate::usb_sub::usb_hid::{resolve_hid_endpoint, HidKeyboardWriter, UsbHid};
use crate::usb_sub::usb_model::{UsbConfiguration, UsbProfile, UsbRuntimeConfig, UsbRuntimeState};
use crate::usb_sub::usb_recovery::UsbRecoveryState;
use crate::usb_sub::usb_serial::UsbSerial;
use crate::usb_sub::usb_storage::UsbStorage;
use crate::usb_sub::{
    NetStatus, UsbError, UsbNcm, UsbResult, UsbUvc, UsbUvcRuntime, UvcFormatKind, NCM_INSTANCE,
    SYS_NET_PATH,
};

const HID_INSTANCE: &str = "hid.hyperusb";
/// 旧版本可能在持久 Gadget 中留下这个链接；新版本只负责解除，不再创建 NKRO。
const LEGACY_NKRO_INSTANCE: &str = "hid.nkro";
const SERIAL_INSTANCE: &str = "acm.hyperusb";
const UVC_INSTANCE: &str = "uvc.hyperusb";
const STORAGE_INSTANCE: &str = "mass_storage.hyperusb";

/// 一个持久的 HyperUSB Composite Gadget。
#[derive(Debug)]
pub struct UsbComposite {
    controller: UsbGadgetController,
}

impl UsbComposite {
    pub fn new(controller: UsbGadgetController) -> Self {
        Self { controller }
    }

    pub fn controller(&self) -> &UsbGadgetController {
        &self.controller
    }

    /// 将持久 Gadget 调整为目标配置，但保持 UDC 未绑定。
    ///
    /// UVC Runtime 必须在 UDC 绑定之前启动：这样内核创建 video 节点时，事件订阅者
    /// 已经就绪，不会错过 Windows 枚举阶段的 Probe/Commit。
    pub fn prepare(
        &self,
        profile: &UsbProfile,
        identity: &crate::usb_sub::GadgetIdentity,
    ) -> UsbResult<()> {
        profile.validate()?;
        info!(
            "Preparing HyperUSB: boot_keyboard={}, serial={}, uvc_formats={}, ncm={}, storage_luns={}",
            profile.keyboard_enabled,
            profile.serial_enabled,
            profile.uvc.as_ref().map_or(0, |uvc| uvc.formats.len()),
            profile.ncm.is_some(),
            profile.storage_luns.len()
        );
        self.controller.unbind()?;

        let result = (|| {
            self.controller.ensure_base(identity)?;
            self.controller.unlink_function(HID_INSTANCE)?;
            self.controller.unlink_function(LEGACY_NKRO_INSTANCE)?;
            self.controller.unlink_function(SERIAL_INSTANCE)?;
            self.controller.unlink_function(UVC_INSTANCE)?;
            self.controller.unlink_function(NCM_INSTANCE)?;
            self.controller.unlink_function(STORAGE_INSTANCE)?;

            if profile.keyboard_enabled {
                let path = self.controller.function_path(HID_INSTANCE)?;
                UsbHid::default().configure_function(path)?;
                self.controller.replace_function_link(HID_INSTANCE)?;
            }

            if profile.serial_enabled {
                let path = self.controller.function_path(SERIAL_INSTANCE)?;
                UsbSerial.configure_function(path)?;
                self.controller.replace_function_link(SERIAL_INSTANCE)?;
            }

            if let Some(uvc) = &profile.uvc {
                let path = self.controller.function_path(UVC_INSTANCE)?;
                UsbUvc.configure_function(path, uvc)?;
                self.controller.replace_function_link(UVC_INSTANCE)?;
            }

            if let Some(ncm) = &profile.ncm {
                let mut path = self.controller.function_path(NCM_INSTANCE)?;
                if ncm.needs_legacy_ifname_repair(&path)? {
                    info!(
                        "Recreating legacy NCM Function to restore the kernel-native interface name: {}",
                        path.display()
                    );
                    self.controller.remove_function(NCM_INSTANCE)?;
                    path = self.controller.function_path(NCM_INSTANCE)?;
                }
                ncm.configure_function(path)?;
                self.controller.replace_function_link(NCM_INSTANCE)?;
            }

            let storage_path = self.controller.function_path(STORAGE_INSTANCE)?;
            if profile.storage_luns.is_empty() {
                UsbStorage::detach_all(storage_path)?;
            } else {
                UsbStorage::new(profile.storage_luns.clone()).reconcile_function(&storage_path)?;
                self.controller.replace_function_link(STORAGE_INSTANCE)?;
            }

            Ok(())
        })();

        if let Err(error) = result {
            warn!("HyperUSB activation failed; rolling back: {error}");
            let rollback = self.deactivate();
            return match rollback {
                Ok(()) => Err(error),
                Err(rollback_error) => Err(UsbError::Unavailable(format!(
                    "激活 USB 失败：{error}；回滚也失败：{rollback_error}"
                ))),
            };
        }
        Ok(())
    }

    /// 输出已准备完成后再绑定 UDC。
    pub fn bind(&self, udc: &str, bind_timeout: Duration) -> UsbResult<()> {
        self.controller.log_uvc_bind_snapshot();
        self.controller.sync_and_bind(udc, bind_timeout)
    }

    /// 将未绑定的持久 Gadget 调整到目标配置并绑定 UDC。
    ///
    /// 仅供不需要 UVC Runtime 的调用方保持兼容；UVC 会话应使用 [`Self::prepare`]
    /// 和 [`Self::bind`]，以便在绑定前建立 V4L2 事件处理线程。
    pub fn activate(
        &self,
        profile: &UsbProfile,
        identity: &crate::usb_sub::GadgetIdentity,
        udc: &str,
        bind_timeout: Duration,
    ) -> UsbResult<()> {
        self.prepare(profile, identity)?;
        if let Err(error) = self.bind(udc, bind_timeout) {
            let rollback = self.deactivate();
            return match rollback {
                Ok(()) => Err(error),
                Err(rollback_error) => Err(UsbError::Unavailable(format!(
                    "激活 USB 失败：{error}；回滚也失败：{rollback_error}"
                ))),
            };
        }
        Ok(())
    }

    /// 解绑并卸载 HyperUSB 自己的 Function，但保留 Gadget 与 Function 目录。
    pub fn deactivate(&self) -> UsbResult<()> {
        debug!("Deactivating HyperUSB functions while preserving Gadget structure");
        let mut errors = Vec::new();
        if let Err(error) = self.controller.unbind() {
            errors.push(error.to_string());
        }
        for instance in [
            HID_INSTANCE,
            LEGACY_NKRO_INSTANCE,
            SERIAL_INSTANCE,
            UVC_INSTANCE,
            NCM_INSTANCE,
            STORAGE_INSTANCE,
        ] {
            if let Err(error) = self.controller.unlink_function(instance) {
                errors.push(error.to_string());
            }
        }
        match self.controller.function_path(STORAGE_INSTANCE) {
            Ok(path) => {
                if let Err(error) = UsbStorage::detach_all(path) {
                    errors.push(error.to_string());
                }
            }
            Err(error) => errors.push(error.to_string()),
        }

        if errors.is_empty() {
            Ok(())
        } else {
            Err(UsbError::Unavailable(format!(
                "停用 USB 时发生错误：{}",
                errors.join("；")
            )))
        }
    }

    pub fn hid_endpoint(&self) -> UsbResult<PathBuf> {
        resolve_hid_endpoint(self.controller.function_path(HID_INSTANCE)?)
    }

    pub fn serial_endpoint(&self) -> UsbResult<PathBuf> {
        UsbSerial::endpoint_path(self.controller.function_path(SERIAL_INSTANCE)?)
    }

    pub fn ncm_ifname(&self, ncm: &UsbNcm) -> UsbResult<String> {
        // ConfigFS 的 ifname 是 hyperusb%d 之类的模板；实际名称由 net core
        // 分配，必须通过 device MAC 在 sysfs 中反查，不能直接返回模板。
        ncm.find_interface(SYS_NET_PATH)
    }
}

/// 一次从 Android USB 切换到 HyperUSB、再安全恢复的完整会话。
pub struct UsbSession {
    composite: UsbComposite,
    android_lease: Option<AndroidUsbLease>,
    config: UsbRuntimeConfig,
    configuration: UsbConfiguration,
    udc: String,
    uvc_runtime: UsbUvcRuntime,
    net_status: NetStatus,
    state: UsbRuntimeState,
    // Explicit stop owns recovery reporting. Drop remains a crash-safety
    // fallback only and must not silently perform a second blocking restore
    // after an explicit attempt has already failed.
    drop_cleanup_allowed: bool,
}

impl UsbSession {
    pub fn start(config: UsbRuntimeConfig, configuration: UsbConfiguration) -> UsbResult<Self> {
        configuration.validate()?;
        if UsbRecoveryState::load(&config.recovery_state_path)?.is_some() {
            return Err(UsbError::Unavailable(format!(
                "发现未恢复的 USB 状态：{}；请先运行 `hyperusbd restore`",
                config.recovery_state_path.display()
            )));
        }
        let controller = match config.gadget_root.as_ref() {
            Some(root) => {
                UsbGadgetController::new(root, &config.gadget_name, &config.configuration_name)?
            }
            None => UsbGadgetController::discover(&config.gadget_name, &config.configuration_name)?,
        };
        let udc = discover_udc()?;
        info!("Starting HyperUSB session on UDC {udc}");
        let mut android_lease = AndroidUsbLease::acquire(
            controller.root(),
            &config.android_gadget_name,
            config.android_release_delay,
            config.udc_settle_delay,
            config.android_restore_timeout,
            config.recovery_state_path.clone(),
        )?;
        let composite = UsbComposite::new(controller);

        let (uvc_runtime, net_status) = match Self::configure_composite_with_runtime(
            &composite,
            &configuration,
            &udc,
            config.udc_bind_timeout,
        ) {
            Ok(result) => result,
            Err(error) => {
                let restore = android_lease.restore();
                return match restore {
                    Ok(()) => Err(error),
                    Err(restore_error) => Err(UsbError::RestoreFailed(format!(
                        "启动 HyperUSB 失败：{error}；恢复 Android USB 也失败：{restore_error}"
                    ))),
                };
            }
        };

        let state = UsbRuntimeState::Active {
            gadget: config.gadget_name.clone(),
            udc: udc.clone(),
            keyboard_enabled: configuration.profile.keyboard_enabled,
            serial_enabled: configuration.profile.serial_enabled,
            uvc_enabled: configuration.profile.uvc.is_some(),
            ncm_enabled: configuration.profile.ncm.is_some(),
            storage_count: configuration.profile.storage_luns.len(),
        };
        Ok(Self {
            composite,
            android_lease: Some(android_lease),
            config,
            configuration,
            udc,
            uvc_runtime,
            net_status,
            state,
            drop_cleanup_allowed: true,
        })
    }

    pub fn state(&self) -> &UsbRuntimeState {
        &self.state
    }

    pub fn udc(&self) -> &str {
        &self.udc
    }

    /// 当前会话实际启用的组合。调用方如需变更，必须通过 [`Self::reconfigure`]，不能
    /// 直接修改这个值后继续向已绑定 Gadget 写入。
    pub fn profile(&self) -> &UsbProfile {
        &self.configuration.profile
    }

    pub fn configuration(&self) -> &UsbConfiguration {
        &self.configuration
    }

    pub fn udc_state_path(&self) -> PathBuf {
        PathBuf::from(format!("/sys/class/udc/{}/state", self.udc))
    }

    pub fn open_keyboard(&self) -> UsbResult<HidKeyboardWriter> {
        if !self.configuration.profile.keyboard_enabled {
            return Err(UsbError::Unavailable("当前 USB 组合未启用键盘".into()));
        }
        HidKeyboardWriter::open(self.composite.hid_endpoint()?, self.udc_state_path())
    }

    /// 已由 Core 发现的 Boot HID endpoint。Manager 只消费这个观察结果，
    /// 不得自行扫描 ConfigFS 或猜测 /dev/hidg 编号。
    pub fn hid_endpoint(&self) -> UsbResult<PathBuf> {
        if !self.configuration.profile.keyboard_enabled {
            return Err(UsbError::Unavailable(
                "当前 USB 组合未启用 Boot Keyboard".into(),
            ));
        }
        self.composite.hid_endpoint()
    }

    pub fn serial_endpoint(&self) -> UsbResult<PathBuf> {
        if !self.configuration.profile.serial_enabled {
            return Err(UsbError::Unavailable(
                "当前 USB 组合未启用 CDC ACM 串口".into(),
            ));
        }
        self.composite.serial_endpoint()
    }

    /// 在同一个 Daemon 会话中替换完整 USB 目标配置。
    ///
    /// ConfigFS 只能在 UDC 未绑定时调整 Function。重配前先关闭旧 UVC Runtime，随后
    /// 准备描述符、启动新的 Runtime、最后绑定 UDC；新配置失败时恢复旧配置。
    pub fn reconfigure(&mut self, configuration: UsbConfiguration) -> UsbResult<()> {
        if matches!(self.state, UsbRuntimeState::Stopped) || self.android_lease.is_none() {
            return Err(UsbError::Unavailable("当前没有活动的 HyperUSB 会话".into()));
        }
        configuration.validate()?;
        let previous = self.configuration.clone();
        self.uvc_runtime.stop()?;
        let (uvc_runtime, net_status) = match Self::configure_composite_with_runtime(
            &self.composite,
            &configuration,
            &self.udc,
            self.config.udc_bind_timeout,
        ) {
            Ok(result) => result,
            Err(error) => match Self::configure_composite_with_runtime(
                &self.composite,
                &previous,
                &self.udc,
                self.config.udc_bind_timeout,
            ) {
                Ok((runtime, _)) => {
                    self.uvc_runtime = runtime;
                    return Err(error);
                }
                Err(rollback_error) => {
                    let stop_error = self.stop().err();
                    return Err(UsbError::RestoreFailed(format!(
                        "新配置应用失败：{error}；旧配置恢复失败：{rollback_error}{}",
                        stop_error
                            .map(|value| format!("；Android USB 恢复也失败：{value}"))
                            .unwrap_or_default()
                    )));
                }
            },
        };

        self.configuration = configuration;
        self.uvc_runtime = uvc_runtime;
        self.net_status = net_status;
        self.refresh_state();
        Ok(())
    }

    pub fn net_status(&self) -> &NetStatus {
        &self.net_status
    }

    pub fn set_uvc_streaming(&self, enabled: bool) -> UsbResult<()> {
        self.uvc_runtime.set_streaming(enabled)
    }

    pub fn notify_uvc_format(
        &self,
        format: UvcFormatKind,
        width: u32,
        height: u32,
        fps: u32,
    ) -> UsbResult<()> {
        self.uvc_runtime.notify_format(format, width, height, fps)
    }

    fn resolve_net_status(composite: &UsbComposite, profile: &UsbProfile) -> UsbResult<NetStatus> {
        let Some(ncm) = profile.ncm.as_ref() else {
            return Ok(NetStatus::disabled());
        };
        let ifname = composite.ncm_ifname(ncm)?;
        info!("CDC-NCM actual interface name: {ifname}");
        Ok(NetStatus::active(ncm, ifname))
    }

    /// 严格维持 UVC 的正确时序：Runtime 先于 UDC 绑定，且任何中途失败都会释放
    /// V4L2 fd，再解除 ConfigFS Function。
    fn configure_composite_with_runtime(
        composite: &UsbComposite,
        configuration: &UsbConfiguration,
        udc: &str,
        bind_timeout: Duration,
    ) -> UsbResult<(UsbUvcRuntime, NetStatus)> {
        composite.prepare(&configuration.profile, &configuration.identity)?;
        let mut runtime = match UsbUvcRuntime::start(configuration.profile.uvc.as_ref()) {
            Ok(runtime) => runtime,
            Err(error) => {
                let _ = composite.deactivate();
                return Err(error);
            }
        };
        if let Err(error) = composite.bind(udc, bind_timeout) {
            let _ = runtime.stop();
            let _ = composite.deactivate();
            return Err(error);
        }
        match Self::resolve_net_status(composite, &configuration.profile) {
            Ok(net_status) => Ok((runtime, net_status)),
            Err(error) => {
                let _ = runtime.stop();
                let _ = composite.deactivate();
                Err(error)
            }
        }
    }

    fn refresh_state(&mut self) {
        self.state = UsbRuntimeState::Active {
            gadget: self.config.gadget_name.clone(),
            udc: self.udc.clone(),
            keyboard_enabled: self.configuration.profile.keyboard_enabled,
            serial_enabled: self.configuration.profile.serial_enabled,
            uvc_enabled: self.configuration.profile.uvc.is_some(),
            ncm_enabled: self.configuration.profile.ncm.is_some(),
            storage_count: self.configuration.profile.storage_luns.len(),
        };
    }

    /// 恢复异常退出时遗留的 Android USB 状态。
    ///
    /// 必须先解除 HyperUSB 自己的 UDC 绑定，再把 Android 原始属性写回；否则 Android
    /// Gadget 很可能因 UDC 仍被占用而无法重新出现。
    pub fn restore_persisted(config: UsbRuntimeConfig) -> UsbResult<()> {
        let controller = match config.gadget_root.as_ref() {
            Some(root) => {
                UsbGadgetController::new(root, &config.gadget_name, &config.configuration_name)?
            }
            None => UsbGadgetController::discover(&config.gadget_name, &config.configuration_name)?,
        };
        let composite = UsbComposite::new(controller);
        let deactivate = composite.deactivate();
        let restore = restore_android_usb_from_state(
            composite.controller().root(),
            &config.android_gadget_name,
            config.android_restore_timeout,
            &config.recovery_state_path,
        );
        match (deactivate, restore) {
            (Ok(()), Ok(())) => Ok(()),
            (Err(error), Ok(())) | (Ok(()), Err(error)) => Err(error),
            (Err(deactivate_error), Err(restore_error)) => Err(UsbError::Unavailable(format!(
                "解除 HyperUSB 绑定失败：{deactivate_error}；恢复 Android USB 也失败：{restore_error}"
            ))),
        }
    }

    pub fn stop(&mut self) -> UsbResult<()> {
        self.drop_cleanup_allowed = false;
        self.stop_inner()
    }

    fn stop_inner(&mut self) -> UsbResult<()> {
        if matches!(self.state, UsbRuntimeState::Stopped) {
            self.net_status = NetStatus::disabled();
            return Ok(());
        }

        let stop_uvc = self.uvc_runtime.stop();
        // Release the V4L2 fd before ConfigFS removes the UVC function and
        // invalidates its video node.
        let deactivate = self.composite.deactivate();
        let restore = match self.android_lease.as_mut() {
            Some(lease) => lease.restore(),
            None => Ok(()),
        };
        // Preserve the lease and session context unless Android USB is known
        // to be back. A later explicit Restore can then retry instead of
        // relying on Drop or losing the only recovery state.
        if deactivate.is_ok() && restore.is_ok() {
            self.android_lease = None;
            self.state = UsbRuntimeState::Stopped;
            self.net_status = NetStatus::disabled();
            info!("HyperUSB session stopped");
        }

        match (deactivate, restore, stop_uvc) {
            (Ok(()), Ok(()), Ok(())) => Ok(()),
            (Err(error), Ok(()), Ok(())) => Err(error),
            (Ok(()), Ok(()), Err(uvc_error)) => {
                Err(UsbError::Unavailable(format!("停止 UVC Runtime 失败：{uvc_error}")))
            }
            (Ok(()), Err(restore_error), Ok(())) => Err(UsbError::RestoreFailed(format!(
                "恢复 Android USB 失败：{restore_error}"
            ))),
            (Ok(()), Err(restore_error), Err(uvc_error)) => {
                Err(UsbError::RestoreFailed(format!(
                    "恢复 Android USB 失败：{restore_error}；停止 UVC Runtime 失败：{uvc_error}"
                )))
            }
            (Err(deactivate_error), Ok(()), Err(uvc_error)) => Err(
                UsbError::RestoreFailed(format!(
                    "停用 HyperUSB 失败：{deactivate_error}；停止 UVC Runtime 失败：{uvc_error}"
                )),
            ),
            (Err(deactivate_error), Err(restore_error), Ok(())) => Err(
                UsbError::RestoreFailed(format!(
                    "停用 HyperUSB 失败：{deactivate_error}；恢复 Android USB 也失败：{restore_error}"
                )),
            ),
            (Err(deactivate_error), Err(restore_error), Err(uvc_error)) => Err(
                UsbError::RestoreFailed(format!(
                    "停用 HyperUSB 失败：{deactivate_error}；恢复 Android USB 也失败：{restore_error}；停止 UVC Runtime 失败：{uvc_error}"
                )),
            ),
        }
    }
}

impl Drop for UsbSession {
    fn drop(&mut self) {
        if self.drop_cleanup_allowed {
            let _ = self.stop_inner();
        }
    }
}
