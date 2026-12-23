
namespace UsageWindows

theorem token_guard_exact (a b : UInt64) :
    add_u64_fits a b = true ↔ a.toNat + b.toNat < 18446744073709551616 := by
  have bound : b.toNat < 18446744073709551616 := b.toNat_lt
  have hb : b ≤ 18446744073709551615 := by rw [UInt64.le_iff_toNat_le]; change b.toNat ≤ 18446744073709551615; omega
  simp [add_u64_fits, UInt64.le_iff_toNat_le, UInt64.toNat_sub_of_le _ _ hb]
  omega

theorem guarded_tokens (a b : UInt64) (h : add_u64_fits a b = true) :
    add_u64 a b = some (a + b) := by
  simp [add_u64, raven_add_u64, (token_guard_exact a b).mp h]

theorem hour_conversion_safe (h : UInt32) : hours_to_seconds_no_fault h := by
  have bound := h.toNat_lt
  have cast_ok : (Int64.ofInt (h.toNat : Int)).toInt = (h.toNat : Int) := by
    apply Int64.toInt_ofInt_of_le
    all_goals omega
  have valid : -9223372036854775808 ≤ (Int64.ofInt (h.toNat : Int)).toInt * (3600 : Int64).toInt ∧
      (Int64.ofInt (h.toNat : Int)).toInt * (3600 : Int64).toInt ≤ 9223372036854775807 := by
    rw [cast_ok, show (3600 : Int64).toInt = 3600 by decide]
    omega
  unfold hours_to_seconds_no_fault hours_to_seconds raven_mul_i64 raven_ofint_i64
  rw [ite_eq_left valid]
  rfl

end UsageWindows
