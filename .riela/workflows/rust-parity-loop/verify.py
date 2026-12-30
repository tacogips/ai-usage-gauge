from pathlib import Path
import sys
import json
import os
import subprocess

root = Path(__file__).resolve().parents[3]
os.chdir(root)
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import raven_paths
log = raven_paths.output_dir() / "rust-parity-loop.log"
commands = [
    ["python3", "-B", "tests/ui_boundary.py"],
    ["lean", "odin/gauge_app/proofs/FilterPrefs.lean"],
    ["lean", "odin/gauge_app/proofs/FoldPlan.lean"],
    ["quint", "run", "--invariant=inv", "--max-samples=1000", "odin/gauge_app/filter_prefs.qnt"],
    ["quint", "run", "--invariant=inv", "--max-samples=1000", "odin/gauge_app/remote_status.qnt"],
    ["odin", "test", "odin/usage_sources", "-vet", "-custom-attribute:raven_checked", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"],
    ["odin", "test", "odin/dashboard_scene", "-vet", "-custom-attribute:raven_checked", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-collection:gekko=vendor/gekko"],
    ["odin", "test", "odin/gauge_app", "-vet", "-custom-attribute:raven_checked", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-collection:gekko=vendor/gekko"],
    ["odin", "test", "odin/gauge_app/app", "-vet", "-custom-attribute:raven_checked", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-collection:gekko=vendor/gekko",
     "-define:ODIN_TEST_NAMES=" + ",".join([
         "filter_prefs_roundtrip_all_valid", "filter_prefs_rejects_malformed", "filter_prefs_disk_save_and_restore",
         "view_prefs_roundtrip", "view_prefs_rejects_malformed", "view_prefs_normalize_scopes_key",
         "view_prefs_disk_save_and_restore",
         "chart_colors_parse_shapes", "chart_colors_reject_invalid", "override_file_keeps_last_good",
         "colors_clone_is_deep",
         "remote_parse_compact_and_rust_shapes", "remote_parse_rejects_unsafe_and_unsupported",
         "remote_classify_table", "remote_note_is_empty_when_all_ok", "remote_request_after_shutdown_is_refused",
         "dir_cache_fold_conserves_totals", "dir_cache_scan_and_persist_roundtrip",
         "dir_label_machine_scope_wins", "dir_label_ambiguous_dropped",
         "dir_label_invalid_rejected", "dir_label_refresh_keeps_last_good",
     ])],
    ["odin", "test", "odin/resident_app", "-vet", "-custom-attribute:raven_checked", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-collection:gekko=vendor/gekko",
     "-define:ODIN_TEST_NAMES=admit_rejects_bad_borrowed_fields,saved_provider_is_restored_and_a_missing_key_kept,toolbar_release_and_subscription_snapshot"],
    ["mise", "run", "build:gauge-bundle"],
]
passed = False
with log.open("w") as out:
    try:
        for command in commands:
            print("$", *command, file=out, flush=True)
            result = subprocess.run(command, stdout=out, stderr=subprocess.STDOUT,
                                    env=dict(os.environ, MISE_JOBS="1"))
            print("exit", result.returncode, file=out, flush=True)
            if result.returncode != 0:
                break
        else:
            passed = True
    except OSError as error:
        print(error, file=out)
print(json.dumps(dict(passed=passed, log=str(log))))
