import odin.tray_host.proofs.TrayHost

/-!
Test-only evaluator for the differential oracle. It reads the corpus named by
`TRAY_HOST_ORACLE_IN` (lines `<index> <tag> <natural inputs>`) and prints
`ORACLE <index> <result>` for the independent definitions in `TrayHost.lean`.
It restates nothing from Odin.-/

-- Evaluates maxRows 67 and strip bounds 1945 / 3890 from TrayHost.
open TrayHost

instance (w1 h1 w2 h2 : Nat) : Decidable (stripOk w1 h1 w2 h2) := by
  unfold stripOk; infer_instance

instance (w1 h1 w2 h2 : Nat) : Decidable (gaugeOk w1 h1 w2 h2) := by
  unfold gaugeOk; infer_instance

def verdictCode : Verdict → Nat
  | .ok => 0
  | .staleHandle => 1
  | .staleRevision => 2
  | .foreign => 3
  | .staleGen => 4
  | .closed => 5
  | .unknown => 6
  | .disabled => 7
  | .busy => 8

def optStr : Option Nat → String
  | none => "n"
  | some v => toString v

def boolStr (b : Bool) : String := if b then "1" else "0"

def evalCase (tag : String) (a : List Nat) : String :=
  match tag, a with
  | "lookup", [id, n] => optStr (TrayHost.lookup id n)
  | "replace", [rev] => optStr (TrayHost.replace rev)
  | "strip", [w1, h1, w2, h2] => boolStr (decide (stripOk w1 h1 w2 h2))
  | "gauge", [w1, h1, w2, h2] => boolStr (decide (gaugeOk w1 h1 w2 h2))
  | "route", [bs, bl, br, bi, bg, es, el, er, vi, vg, cl, cnt, id, kind, en, pend, pub] =>
      toString (verdictCode
        (TrayHost.route ⟨bs, bl, br, bi, bg⟩ es el er vi vg cl cnt id kind en pend pub))
  | _, _ => "bad"

def runCorpus : IO Unit := do
  let some path ← IO.getEnv "TRAY_HOST_ORACLE_IN"
    | throw (IO.userError "TRAY_HOST_ORACLE_IN is not set")
  let text ← IO.FS.readFile path
  for line in text.splitOn "\n" do
    if line.isEmpty then
      continue
    match line.splitOn " " with
    | idx :: tag :: rest =>
        IO.println s!"ORACLE {idx} {evalCase tag (rest.map String.toNat!)}"
    | _ => throw (IO.userError s!"malformed corpus line: {line}")

#eval runCorpus
