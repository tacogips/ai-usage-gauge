import Std

namespace Quota
-- Seconds use the same clock for both observations. On a tie the
-- dedicated provider response wins. 0 = neither, 1 = cache, 2 = log.
def pick (cache log : Option Int) (now : Int) : Nat :=
  let usable := fun t : Int => decide (t ≤ now + 60)
  match cache.filter usable, log.filter usable with
  | none, none => 0
  | some _, none => 1
  | none, some _ => 2
  | some c, some l => if c < l then 2 else 1

theorem newest (c l now : Int) (hc : c ≤ now + 60) (hl : l ≤ now + 60) :
    pick (some c) (some l) now = 2 ↔ c < l := by
  simp [pick, Option.filter, hc, hl]

theorem tie (t now : Int) (h : t ≤ now + 60) :
    pick (some t) (some t) now = 1 := by
  simp [pick, Option.filter, h]

theorem future (c : Option Int) (l now : Int) (h : now + 60 < l) :
    pick c (some l) now = pick c none now := by
  have neg : ¬ l ≤ now + 60 := by omega
  simp [pick, Option.filter, neg]

theorem cleared (now : Int) : pick none none now = 0 := by rfl
end Quota
