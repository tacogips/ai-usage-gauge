"""One-time offline reference capture. Run from the Gauge checkout with cargo and rustc on PATH."""
import sys
from pathlib import Path
import hashlib
import json
import subprocess
import tempfile



sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_paths
commit = '163980da7b7c6e8ac473dd12a56a056b564994a3'
app = 'crates/ai-usage-app/'
def digest(b):
    return hashlib.sha256(b).hexdigest()
def blob(path):
    return subprocess.check_output(['git','show',commit+':'+path])
def capture(work):
    source = blob(app+'src/tray_icons.rs')
    lock = blob('Cargo.lock')
    meta = {'commit':commit, 'Cargo.lock':digest(lock), 'tray_icons.rs':digest(source),
            'rustc':subprocess.check_output(['rustc','-Vv'],text=True).strip(),
            'cargo':subprocess.check_output(['cargo','-V'],text=True).strip(),
            'inputs':{},'sha256':{}}
    (work/'src').mkdir()
    for asset in ('claude','chatgpt'):
        data = blob(app+'assets/'+asset+'-template.png')
        (work/'src'/(asset+'.png')).write_bytes(data)
        meta['inputs'][asset] = digest(data)
    (work/'Cargo.lock').write_bytes(lock)
    (work/'Cargo.toml').write_text("""[package]
name = "frozen-tray"
edition = "2024"
version = "0.0.0"
[dependencies]
tiny-skia = "=0.11.4"
png = "=0.17.16"
[workspace]
""")
    lines = source.decode().splitlines(True)
    assert lines[36].startswith("pub struct Artwork") and lines[236].startswith("pub struct TrayIconRenderer")
    subset = ''.join(lines[2:11]+lines[35:236]+lines[514:])
    (work/'src/main.rs').write_text(subset + """
fn main() {
    for (name,art) in [
        ("claude",png_art(include_bytes!("claude.png"))),
        ("codex",png_art(include_bytes!("chatgpt.png"))),
        ("gemini",gemini_art()), ("kiro",kiro_art()), ("muse",muse_art())] {
        assert_eq!(art.solid.len(), 36*36);
        std::fs::write(format!("out/{name}.alpha"), art.solid).unwrap();
    }
    for n in ["missing","0","1","10","30","55","85","100"] {
        let icon=render_usage_bar_icon(n.parse::<f64>().ok());
        assert_eq!((icon.width,icon.height,icon.rgba.len()), (220,36,220*36*4));
        std::fs::write(format!("out/bar-{n}.rgba"),icon.rgba).unwrap();
    }
}
""")
    out = work/'out'
    out.mkdir()
    subprocess.run(['cargo','run','--offline','--quiet'], cwd=work, check=True)
    for path in sorted(out.iterdir()):
        meta['sha256'][path.name]=digest(path.read_bytes())
    assert len(meta['sha256'])==13
    (out/'manifest.json').write_text(json.dumps(meta,indent=2)+'\n')
if __name__=='__main__':
    here = Path(__file__).resolve().parent
    with tempfile.TemporaryDirectory(dir=raven_paths.output_dir()) as name:
        work = Path(name).resolve()
        capture(work)
        expected = json.loads((here / "manifest.json").read_bytes())
        actual = json.loads((work / "out/manifest.json").read_bytes())
        for key in ("commit", "Cargo.lock", "tray_icons.rs", "inputs", "sha256"):
            if actual[key] != expected[key]:
                raise SystemExit(f"Reference drift in {key}")
        for filename in expected["sha256"]:
            if (work / "out" / filename).read_bytes() != (here / filename).read_bytes():
                raise SystemExit(f"Capture mismatch in {filename}")
        print("All 13 frozen captures reproduced")
