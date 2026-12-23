package usage_boundaries

import "core:testing"
import w "../../odin/usage_windows"

// Independent of the March-based ordinal formula. Count calendar days
// forward from 1 January 1 (Monday, 719162 days before the Unix epoch).
@(test)
gregorian_domain :: proc(t: ^testing.T) {
    ordinal := i64(-719162)
    for year := i32(0); year >= w.DATE_MIN_YEAR; year -= 1 {
        ordinal -= 365
        if year%4 == 0 && (year%100 != 0 || year%400 == 0) {
            ordinal -= 1
        }
    }
    lengths := [12]u8{31,28,31,30,31,30,31,31,30,31,30,31}
    for year in w.DATE_MIN_YEAR ..= w.DATE_MAX_YEAR {
        lengths[1] = 29 if year%4 == 0 && (year%100 != 0 || year%400 == 0) else 28
        for length, i in lengths {
            for day in 1 ..= int(length) {
                date := w.Date{year, u8(i+1), u8(day)}
                if !w.date_valid(date) || w.date_ordinal(date) != ordinal ||
                   w.date_from_ordinal(ordinal) != date ||
                   w.date_weekday_from_monday(date) != int(((ordinal+3)%7+7)%7) {
                    testing.expectf(t, false, "calendar mismatch at %v, ordinal %d", date, ordinal)
                    return
                }
                ordinal += 1
            }
            testing.expect(t, !w.date_valid({year, u8(i+1), length+1}))
        }
    }
    testing.expect_value(t, ordinal, i64(2932897))
}

@(test)
floor_near_limits :: proc(t: ^testing.T) {
    for width in ([5]i64{1, 900, 3600, 86400, max(i64)}) {
        for anchor in ([3]i64{min(i64), 0, max(i64)-7200}) {
            for delta in 0..=7200 {
                x := anchor+i64(delta)
                n, d := i128(x), i128(width)
                expected := n - ((n%d+d)%d)
                fits := expected >= i128(min(i64))
                if w.floor_multiple_fits(x, width) != fits ||
                   (fits && i128(w.floor_multiple(x, width)) != expected) {
                    testing.expectf(t, false, "floor mismatch at %d width %d", x, width)
                    return
                }
            }
        }
    }
}
