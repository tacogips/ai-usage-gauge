/-
Test-only executable driver for the decisions proved in TrayModel.lean.

`check.py` writes `TrayModel.lean` followed by this file into the run directory
and runs `lean --run` on the result, so the functions executed here are exactly
the proved definitions (no copy). Each stdin line is one case, whitespace
separated, first word is the case kind. Each stdout line repeats the inputs and
appends ` => ` and the decision. The Python generator independently computes the
same lines; the Odin test compares production decisions with these lines.

Inputs: unsigned values are decimal Nat, signed seconds are decimal Int, flags
are 0 or 1, binary64 values are their 64-bit patterns in decimal. Chart sets are
in table index space (0..11); the Odin test maps them to the sparse hardware bits.
-/

open TrayModel

def flag (b : Bool) : String := if b then "1" else "0"

def fmtFrac : Frac → String
  | Frac.absent => "absent"
  | Frac.zero => "zero"
  | Frac.one => "one"
  | Frac.ratio n d => s!"ratio {n} {d}"

def handle (ws : List String) : Option String :=
  match ws with
  | ["title", m, s, neg] =>
      let q := titleQ m.toNat! (10 ^ s.toNat!)
      some s!"title {m} {s} {neg} => {q} {flag (showMinus (neg == "1") q)}"
  | ["cents", m, s, neg] =>
      let q := centsQ m.toNat! (10 ^ s.toNat!)
      some s!"cents {m} {s} {neg} => {q} {flag (showMinus (neg == "1") q)}"
  | ["count", secs] =>
      let n := secs.toInt!.toNat
      some s!"count {secs} => {cdKindN n} {cdMajorN n} {cdMinorN n}"
  | ["until", rs, rn, ns, nn] =>
      some s!"until {rs} {rn} {ns} {nn} => {secsUntil rs.toInt! rn.toNat! ns.toInt! nn.toNat!}"
  | ["frac", neg, sm, ss, bm, bs] =>
      let r := classify (neg == "1") sm.toNat! ss.toNat! bm.toNat! bs.toNat!
      some s!"frac {neg} {sm} {ss} {bm} {bs} => {fmtFrac r}"
  | ["bar", bits] =>
      some s!"bar {bits} => {colorOfBits bits.toNat!}"
  | ["pie", n, i] =>
      some s!"pie {n} {i} => {flag (pieEnabledN n.toNat! i.toNat!)} {clickPie n.toNat! i.toNat!}"
  | ["norm", n] =>
      some s!"norm {n} => {normSet n.toNat!}"
  | "reduce" :: rest =>
      if rest.length = 16 then
        let v := rest.map String.toNat!
        let g := fun (i : Nat) => v.getD i 0
        let a0 := g 3
        let a1 := g 7
        let a2 := g 11
        let a3 := g 15
        let ao := alphaOut a0 a1 a2 a3
        let ch := fun (k : Nat) => chanOut (g k) (g (4 + k)) (g (8 + k)) (g (12 + k)) a0 a1 a2 a3
        some s!"reduce {String.intercalate " " rest} => {ch 0} {ch 1} {ch 2} {ao}"
      else none
  | _ => none

partial def loop (h : IO.FS.Stream) : IO Unit := do
  let line ← h.getLine
  if line.isEmpty then
    return
  let ws := (line.trimAscii.toString.splitOn " ").filter (fun w => w != "")
  if ws.isEmpty then
    loop h
  else
    if let some out := handle ws then
      IO.println out
    else
      throw (IO.userError s!"unsupported case: {line}")
    loop h

def main : IO Unit := do
  let stdin ← IO.getStdin
  loop stdin
