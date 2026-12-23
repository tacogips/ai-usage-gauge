import Std

namespace GaugePackedIdentity

-- Every group can introduce at most one new string per identity field.
-- Sharing a previously interned string charges zero bytes for that field.
structure Charge where
  machine : Nat
  agent : Nat
  model : Nat
  machineFits : machine ≤ 256
  agentFits : agent ≤ 24
  modelFits : model ≤ 256

def bytes (c : Charge) := c.machine + c.agent + c.model

theorem storage_bound (cs : List Charge) :
    (cs.map bytes).sum ≤ cs.length * 536 := by
  induction cs with
  | nil => simp
  | cons c cs ih =>
    have := c.machineFits
    have := c.agentFits
    have := c.modelFits
    simp only [List.map_cons, List.sum_cons, List.length_cons]
    unfold bytes at *
    omega

theorem capacity (cs : List Charge) (h : cs.length ≤ 1024) :
    (cs.map bytes).sum ≤ 548864 := by
  have := storage_bound cs
  omega

theorem checked_span (off len used : Nat) (limit : Nat)
    (ho : off ≤ used) (hl : len ≤ used - off) (hu : used ≤ 548864)
    (hf : len ≤ limit) (hm : limit ≤ 256) :
    off + len ≤ used ∧ off + len < 2^32 ∧ len < 2^16 := by omega

theorem lookup_after_copy (beforeBytes field afterBytes : List UInt8) :
    ((beforeBytes ++ field ++ afterBytes).drop beforeBytes.length).take field.length = field := by
  simp [List.append_assoc]

#guard 1024 * (256 + 24 + 256) == 548864
#guard 256 * 256 + 5 + 6 > 65535
#guard 1024 * 256 + 5 + 6 < 2 ^ 32

end GaugePackedIdentity
