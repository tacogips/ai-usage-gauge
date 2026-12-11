use std::fs::{self, File, OpenOptions};
use std::io::{ErrorKind, Read, Write};
use std::os::fd::AsRawFd;
use std::os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::Path;

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

pub const STATE_LOCK_FILENAME: &str = "state.lock";
pub const CONTROL_DESCRIPTOR_FILENAME: &str = "control.json";
const MAX_CONTROL_DESCRIPTOR_BYTES: usize = 65_536;

/// Fail-closed check ensuring `state_dir` exists (created with `0700` if absent),
/// is a real directory (never a symlink), is owned by the current UID, and has mode `0700`.
pub fn ensure_safe_state_dir(state_dir: &Path) -> Result<(), String> {
    match fs::symlink_metadata(state_dir) {
        Err(err) if err.kind() == ErrorKind::NotFound => {
            fs::create_dir_all(state_dir)
                .map_err(|e| format!("failed to create state dir {}: {e}", state_dir.display()))?;
            fs::set_permissions(state_dir, fs::Permissions::from_mode(0o700)).map_err(|e| {
                format!(
                    "failed to chmod 0700 state dir {}: {e}",
                    state_dir.display()
                )
            })?;
        }
        Err(err) => {
            return Err(format!(
                "failed to stat state dir {}: {err}",
                state_dir.display()
            ));
        }
        Ok(_) => {}
    }
    validate_safe_state_dir(state_dir)
}

fn validate_safe_state_dir(state_dir: &Path) -> Result<(), String> {
    let meta = fs::symlink_metadata(state_dir)
        .map_err(|e| format!("failed to stat state dir {}: {e}", state_dir.display()))?;
    let current_uid = unsafe { libc::getuid() };
    if !meta.file_type().is_dir() {
        return Err(format!(
            "unsafe state dir {} (not a regular directory)",
            state_dir.display()
        ));
    }
    if meta.uid() != current_uid {
        return Err(format!(
            "unsafe state dir {} (uid {} != {})",
            state_dir.display(),
            meta.uid(),
            current_uid
        ));
    }
    if meta.mode() & 0o7777 != 0o700 {
        return Err(format!(
            "unsafe state dir {} (mode {:04o} != 0700)",
            state_dir.display(),
            meta.mode() & 0o7777
        ));
    }
    Ok(())
}

fn validate_file_metadata(path: &Path, meta: &fs::Metadata) -> Result<(), String> {
    let current_uid = unsafe { libc::getuid() };
    if !meta.file_type().is_file() {
        return Err(format!(
            "unsafe file {} (not a regular file)",
            path.display()
        ));
    }
    if meta.nlink() != 1 {
        return Err(format!(
            "unsafe file {} (hard link count {} != 1)",
            path.display(),
            meta.nlink()
        ));
    }
    if meta.uid() != current_uid {
        return Err(format!(
            "unsafe file {} (uid {} != {})",
            path.display(),
            meta.uid(),
            current_uid
        ));
    }
    if meta.mode() & 0o7777 != 0o600 {
        return Err(format!(
            "unsafe file {} (mode {:04o} != 0600)",
            path.display(),
            meta.mode() & 0o7777
        ));
    }
    Ok(())
}

fn validate_safe_regular_file(path: &Path) -> Result<(), String> {
    let meta = fs::symlink_metadata(path)
        .map_err(|e| format!("failed to stat {}: {e}", path.display()))?;
    validate_file_metadata(path, &meta)
}

/// RAII exclusive advisory file lock (`flock(LOCK_EX)`) over `<state_dir>/state.lock`.
pub struct StateFileLock {
    file: File,
}

impl StateFileLock {
    pub fn acquire(state_dir: &Path) -> Result<Self, String> {
        ensure_safe_state_dir(state_dir)?;
        let lock_path = state_dir.join(STATE_LOCK_FILENAME);
        if fs::symlink_metadata(&lock_path).is_ok() {
            validate_safe_regular_file(&lock_path)?;
        }
        let file = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .mode(0o600)
            .custom_flags(libc::O_NOFOLLOW)
            .open(&lock_path)
            .map_err(|e| format!("failed to open lock file {}: {e}", lock_path.display()))?;

        let meta = file
            .metadata()
            .map_err(|e| format!("failed to fstat lock file {}: {e}", lock_path.display()))?;
        validate_file_metadata(&lock_path, &meta)?;

        let fd = file.as_raw_fd();
        loop {
            let rc = unsafe { libc::flock(fd, libc::LOCK_EX) };
            if rc == 0 {
                break;
            }
            let err = std::io::Error::last_os_error();
            if err.kind() == ErrorKind::Interrupted {
                continue;
            }
            return Err(format!(
                "failed to acquire flock on {}: {err}",
                lock_path.display()
            ));
        }

        Ok(Self { file })
    }
}

impl Drop for StateFileLock {
    fn drop(&mut self) {
        let _ = unsafe { libc::flock(self.file.as_raw_fd(), libc::LOCK_UN) };
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ControlDescriptor {
    pub pid: u32,
    pub port: u16,
    pub token: String,
    pub started_at: DateTime<Utc>,
}

/// Fail-closed read of `<state_dir>/control.json`.
/// Returns `Ok(None)` when the directory or descriptor file is absent.
/// Returns `Err` on symlinks, hard links, non-regular files, wrong ownership, or unsafe mode.
pub fn read_control_descriptor(state_dir: &Path) -> Result<Option<ControlDescriptor>, String> {
    match fs::symlink_metadata(state_dir) {
        Err(err) if err.kind() == ErrorKind::NotFound => return Ok(None),
        Err(err) => {
            return Err(format!(
                "failed to stat state dir {}: {err}",
                state_dir.display()
            ));
        }
        Ok(_) => validate_safe_state_dir(state_dir)?,
    }

    let path = state_dir.join(CONTROL_DESCRIPTOR_FILENAME);
    match fs::symlink_metadata(&path) {
        Err(err) if err.kind() == ErrorKind::NotFound => return Ok(None),
        Err(err) => {
            return Err(format!("failed to stat {}: {err}", path.display()));
        }
        Ok(meta) => validate_file_metadata(&path, &meta)?,
    }

    let mut file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW)
        .open(&path)
        .map_err(|e| format!("failed to open {}: {e}", path.display()))?;
    let meta = file
        .metadata()
        .map_err(|e| format!("failed to fstat {}: {e}", path.display()))?;
    validate_file_metadata(&path, &meta)?;

    if meta.len() > MAX_CONTROL_DESCRIPTOR_BYTES as u64 {
        return Err(format!(
            "control descriptor {} exceeds maximum size",
            path.display()
        ));
    }

    let mut bytes = Vec::with_capacity(meta.len() as usize);
    file.read_to_end(&mut bytes)
        .map_err(|e| format!("failed to read {}: {e}", path.display()))?;
    let desc: ControlDescriptor = serde_json::from_slice(&bytes)
        .map_err(|e| format!("failed to parse {}: {e}", path.display()))?;
    Ok(Some(desc))
}

/// Atomically writes `<state_dir>/control.json` with mode `0600` in a `0700` directory.
pub fn write_control_descriptor(state_dir: &Path, desc: &ControlDescriptor) -> Result<(), String> {
    ensure_safe_state_dir(state_dir)?;
    let path = state_dir.join(CONTROL_DESCRIPTOR_FILENAME);
    if fs::symlink_metadata(&path).is_ok() {
        validate_safe_regular_file(&path)?;
    }

    let mut payload = serde_json::to_vec_pretty(desc)
        .map_err(|e| format!("failed to serialize control descriptor: {e}"))?;
    payload.push(b'\n');

    let temp_path = state_dir.join(format!(".control.{}.tmp", uuid::Uuid::new_v4()));
    let write_res = (|| -> Result<(), String> {
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .custom_flags(libc::O_NOFOLLOW)
            .open(&temp_path)
            .map_err(|e| format!("failed to create temp control file: {e}"))?;
        file.set_permissions(fs::Permissions::from_mode(0o600))
            .map_err(|e| format!("failed to chmod temp control file: {e}"))?;
        file.write_all(&payload)
            .and_then(|_| file.sync_all())
            .map_err(|e| format!("failed to write temp control file: {e}"))?;
        fs::rename(&temp_path, &path)
            .map_err(|e| format!("failed to rename control descriptor: {e}"))?;
        Ok(())
    })();

    if write_res.is_err() {
        let _ = fs::remove_file(&temp_path);
    }
    write_res
}

/// Removes `<state_dir>/control.json` ONLY if its recorded `pid == expected_pid`.
pub fn remove_control_descriptor_if_pid(state_dir: &Path, expected_pid: u32) -> Result<(), String> {
    let Some(desc) = read_control_descriptor(state_dir)? else {
        return Ok(());
    };
    if desc.pid != expected_pid {
        return Ok(());
    }
    let path = state_dir.join(CONTROL_DESCRIPTOR_FILENAME);
    match fs::remove_file(&path) {
        Ok(()) => Ok(()),
        Err(err) if err.kind() == ErrorKind::NotFound => Ok(()),
        Err(err) => Err(format!("failed to remove {}: {err}", path.display())),
    }
}

/// Returns `true` if `pid` exists (`kill(pid, 0) == 0` or `EPERM`), `false` on `ESRCH` or invalid PID.
pub fn is_pid_alive(pid: u32) -> bool {
    if pid == 0 || pid > i32::MAX as u32 {
        return false;
    }
    let rc = unsafe { libc::kill(pid as libc::pid_t, 0) };
    if rc == 0 {
        return true;
    }
    matches!(
        std::io::Error::last_os_error().raw_os_error(),
        Some(libc::EPERM)
    )
}

/// Generates a 256-bit random lowercase hex token (64 hex chars).
pub fn generate_control_token() -> String {
    format!(
        "{:x}{:x}",
        uuid::Uuid::new_v4().as_simple(),
        uuid::Uuid::new_v4().as_simple()
    )
}
