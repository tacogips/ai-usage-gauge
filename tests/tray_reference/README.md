# Tray pixel references

These are synthetic, offline outputs of the original tray renderer at
`163980da7b7c6e8ac473dd12a56a056b564994a3`. The five 36 × 36 masks contain
one alpha byte per pixel. The eight 220 × 36 usage bars contain straight
RGBA bytes in row order. The numbers in their filenames are the direct
percentage arguments to the renderer. Missing means no percentage.

Run `python3 -B tests/tray_reference/bars.py --reference-only` from the
repository root to compare the frozen bars with the independent rasterizer.

The following integration checks require the in-progress Odin tray model.
They use Python, Git history and Odin. The mask generator
reads the original artwork from Git and checks every alpha byte. The bar
oracle builds horizontal sample intervals with integer square roots and
compares both display scales to the production renderer via SHA-256.
The frozen Rust comparison allows different antialiasing within two pixels
of the boundaries. It reports maximum premultiplied channel differences
separately for the edge band and interior. Run from the repository root.

```sh
python3 -B odin/tray_model/tools/gen_masks.py --check
python3 -B tests/tray_reference/bars.py
mise exec -- python -B odin/tray_model/check.py
```

To independently reproduce the historical bytes on a machine that already
has the frozen dependencies cached, run the following optional check.
It extracts only the original artwork and bar functions, seeds Cargo with
the historical lock file, runs offline in a temporary directory and compares
the results. It never updates the reference files.

```sh
mise run builds:prepare
mise exec rust@1.100.1 -- python -B tests/tray_reference/capture.py
```
