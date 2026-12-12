//! App Sandbox security-scoped bookmark storage and macOS folder picker (`NSOpenPanel`).

use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

pub const FOLDER_SPECS: [(&str, &str, &str); 3] = [
    ("claude", "Claude Code", "~/.claude"),
    ("codex", "Codex", "~/.codex"),
    (
        "antigravity",
        "Antigravity CLI",
        "~/.gemini/antigravity-cli",
    ),
];

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SandboxFolderStatus {
    pub id: String,
    pub label: String,
    pub hint: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    pub granted: bool,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct BookmarkRecord {
    path: String,
    bookmark_b64: String,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct BookmarkFile {
    #[serde(default)]
    folders: BTreeMap<String, BookmarkRecord>,
}

pub struct SandboxBookmarkStore {
    path: PathBuf,
}

impl SandboxBookmarkStore {
    pub fn new(state_dir: &Path) -> Self {
        Self {
            path: state_dir.join("bookmarks.json"),
        }
    }

    pub fn statuses(&self) -> Vec<SandboxFolderStatus> {
        let file = self.load_file();
        FOLDER_SPECS
            .into_iter()
            .map(|(id, label, hint)| {
                let rec = file.folders.get(id);
                SandboxFolderStatus {
                    id: id.to_owned(),
                    label: label.to_owned(),
                    hint: hint.to_owned(),
                    path: rec.map(|r| r.path.clone()),
                    granted: rec.is_some(),
                }
            })
            .collect()
    }

    pub fn save_bookmark(
        &self,
        id: &str,
        folder_path: &Path,
        bookmark_bytes: &[u8],
    ) -> Result<(), String> {
        let mut file = self.load_file();
        file.folders.insert(
            id.to_owned(),
            BookmarkRecord {
                path: folder_path.to_string_lossy().into_owned(),
                bookmark_b64: b64_encode(bookmark_bytes),
            },
        );
        self.write_file(&file)
    }

    pub fn remove_bookmark(&self, id: &str) -> Result<(), String> {
        let mut file = self.load_file();
        file.folders.remove(id);
        self.write_file(&file)
    }

    pub fn bookmark_bytes(&self, id: &str) -> Option<(PathBuf, Vec<u8>)> {
        let file = self.load_file();
        let rec = file.folders.get(id)?;
        let bytes = b64_decode(&rec.bookmark_b64)?;
        Some((PathBuf::from(&rec.path), bytes))
    }

    fn load_file(&self) -> BookmarkFile {
        fs::read(&self.path)
            .ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok())
            .unwrap_or_default()
    }

    fn write_file(&self, file: &BookmarkFile) -> Result<(), String> {
        if let Some(parent) = self.path.parent() {
            fs::create_dir_all(parent).map_err(|e| format!("create dir failed: {e}"))?;
        }
        let body = serde_json::to_vec_pretty(file).map_err(|e| format!("serialize failed: {e}"))?;
        let tmp = self.path.with_extension("json.tmp");
        fs::write(&tmp, &body).map_err(|e| format!("write failed: {e}"))?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(&tmp, fs::Permissions::from_mode(0o600));
        }
        fs::rename(&tmp, &self.path).map_err(|e| format!("rename failed: {e}"))
    }
}

/// Opens a macOS `NSOpenPanel` (showing hidden dotfiles) and returns the selected directory
/// along with its read-only security-scoped bookmark bytes.
#[cfg(target_os = "macos")]
pub fn pick_folder_with_bookmark(
    title: &str,
    prompt: &str,
) -> Result<Option<(PathBuf, Vec<u8>)>, String> {
    use objc2::MainThreadMarker;
    use objc2_app_kit::{NSModalResponseOK, NSOpenPanel};
    use objc2_foundation::{NSString, NSURLBookmarkCreationOptions};

    let Some(mtm) = MainThreadMarker::new() else {
        return Err("NSOpenPanel must be invoked on the main thread".into());
    };
    let panel = NSOpenPanel::openPanel(mtm);
    panel.setCanChooseFiles(false);
    panel.setCanChooseDirectories(true);
    panel.setAllowsMultipleSelection(false);
    panel.setShowsHiddenFiles(true);
    panel.setTitle(Some(&NSString::from_str(title)));
    panel.setPrompt(Some(&NSString::from_str(prompt)));

    if panel.runModal() != NSModalResponseOK {
        return Ok(None);
    }
    let Some(url) = panel.URL() else {
        return Ok(None);
    };
    let path_str = url
        .path()
        .map(|s| s.to_string())
        .ok_or_else(|| "Selected URL has no filesystem path".to_owned())?;
    let options = NSURLBookmarkCreationOptions::WithSecurityScope
        | NSURLBookmarkCreationOptions::SecurityScopeAllowOnlyReadAccess;
    let data = url
        .bookmarkDataWithOptions_includingResourceValuesForKeys_relativeToURL_error(
            options, None, None,
        )
        .map_err(|e| format!("Failed to create security-scoped bookmark: {e}"))?;
    let bytes = data.to_vec();
    Ok(Some((PathBuf::from(path_str), bytes)))
}

#[cfg(not(target_os = "macos"))]
pub fn pick_folder_with_bookmark(
    _title: &str,
    _prompt: &str,
) -> Result<Option<(PathBuf, Vec<u8>)>, String> {
    Err("Security-scoped bookmarks are only supported on macOS".into())
}

/// RAII guard holding active security-scoped resource access for a resolved macOS bookmark.
#[cfg(target_os = "macos")]
pub struct SecurityScopedGuard {
    url: objc2::rc::Retained<objc2_foundation::NSURL>,
    active: bool,
    path: PathBuf,
}

#[cfg(target_os = "macos")]
impl SecurityScopedGuard {
    pub fn resolve(bookmark_bytes: &[u8]) -> Result<Self, String> {
        use objc2_foundation::{NSData, NSURLBookmarkResolutionOptions, NSURL};

        let data = NSData::with_bytes(bookmark_bytes);
        let mut is_stale = objc2::runtime::Bool::NO;
        let url = unsafe {
            NSURL::URLByResolvingBookmarkData_options_relativeToURL_bookmarkDataIsStale_error(
                &data,
                NSURLBookmarkResolutionOptions::WithSecurityScope,
                None,
                &mut is_stale,
            )
        }
        .map_err(|e| format!("Failed to resolve security-scoped bookmark: {e}"))?;
        let path_str = url
            .path()
            .map(|s| s.to_string())
            .ok_or_else(|| "Resolved bookmark URL has no filesystem path".to_owned())?;
        let active = unsafe { url.startAccessingSecurityScopedResource() };
        Ok(Self {
            url,
            active,
            path: PathBuf::from(path_str),
        })
    }

    pub fn path(&self) -> &Path {
        &self.path
    }
}

#[cfg(target_os = "macos")]
impl Drop for SecurityScopedGuard {
    fn drop(&mut self) {
        if self.active {
            unsafe {
                self.url.stopAccessingSecurityScopedResource();
            }
        }
    }
}

fn b64_encode(input: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(input.len().div_ceil(3) * 4);
    for chunk in input.chunks(3) {
        let b0 = chunk[0];
        let b1 = *chunk.get(1).unwrap_or(&0);
        let b2 = *chunk.get(2).unwrap_or(&0);
        out.push(TABLE[(b0 >> 2) as usize] as char);
        out.push(TABLE[(((b0 & 0x03) << 4) | (b1 >> 4)) as usize] as char);
        if chunk.len() > 1 {
            out.push(TABLE[(((b1 & 0x0f) << 2) | (b2 >> 6)) as usize] as char);
        } else {
            out.push('=');
        }
        if chunk.len() > 2 {
            out.push(TABLE[(b2 & 0x3f) as usize] as char);
        } else {
            out.push('=');
        }
    }
    out
}

fn b64_decode(input: &str) -> Option<Vec<u8>> {
    let bytes: Vec<u8> = input.bytes().filter(|b| !b.is_ascii_whitespace()).collect();
    if !bytes.len().is_multiple_of(4) {
        return None;
    }
    let val = |b: u8| -> Option<u8> {
        match b {
            b'A'..=b'Z' => Some(b - b'A'),
            b'a'..=b'z' => Some(b - b'a' + 26),
            b'0'..=b'9' => Some(b - b'0' + 52),
            b'+' => Some(62),
            b'/' => Some(63),
            _ => None,
        }
    };
    let mut out = Vec::with_capacity(bytes.len() / 4 * 3);
    for chunk in bytes.as_chunks::<4>().0 {
        let v0 = val(chunk[0])?;
        let v1 = val(chunk[1])?;
        out.push((v0 << 2) | (v1 >> 4));
        if chunk[2] != b'=' {
            let v2 = val(chunk[2])?;
            out.push((v1 << 4) | (v2 >> 2));
            if chunk[3] != b'=' {
                let v3 = val(chunk[3])?;
                out.push((v2 << 6) | v3);
            }
        }
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::TempDir;

    #[test]
    fn bookmark_store_roundtrip_and_remove() {
        let dir = TempDir::new().unwrap();
        let store = SandboxBookmarkStore::new(dir.path());
        assert_eq!(store.statuses().len(), 3);
        assert!(store.statuses().iter().all(|s| !s.granted));

        store
            .save_bookmark("claude", Path::new("/Users/test/.claude"), b"fake-bookmark")
            .unwrap();
        let statuses = store.statuses();
        let claude = statuses.iter().find(|s| s.id == "claude").unwrap();
        assert!(claude.granted);
        assert_eq!(claude.path.as_deref(), Some("/Users/test/.claude"));
        let (p, bytes) = store.bookmark_bytes("claude").unwrap();
        assert_eq!(p, PathBuf::from("/Users/test/.claude"));
        assert_eq!(bytes, b"fake-bookmark");

        store.remove_bookmark("claude").unwrap();
        assert!(store.bookmark_bytes("claude").is_none());
    }
}
