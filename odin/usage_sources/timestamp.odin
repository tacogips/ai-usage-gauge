package usage_sources

// Parse the deliberately restricted RFC3339 profile in design.md. Four-digit
// years keep the civil-to-Unix calculation safely within i64.
@(private)
parse_timestamp :: proc(s: string) -> (Instant, bool) {
	if len(s) < 20 { return {}, false }
	if s[4] != '-' || s[7] != '-' || (s[10] != 'T' && s[10] != 't') ||
	   s[13] != ':' || s[16] != ':' { return {}, false }
	y, ok_y := decimal_part(s, 0, 4)
	m, ok_m := decimal_part(s, 5, 2)
	d, ok_d := decimal_part(s, 8, 2)
	h, ok_h := decimal_part(s, 11, 2)
	minute, ok_min := decimal_part(s, 14, 2)
	sec, ok_s := decimal_part(s, 17, 2)
	if !ok_y || !ok_m || !ok_d || !ok_h || !ok_min || !ok_s ||
	   m < 1 || m > 12 || h > 23 || minute > 59 || sec > 59 { return {}, false }
	days_in_month := [12]int{31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31}
	if y % 4 == 0 && (y % 100 != 0 || y % 400 == 0) { days_in_month[1] = 29 }
	if d < 1 || d > days_in_month[m-1] { return {}, false }
	i := 19
	nanos: u32
	if s[i] == '.' {
		i += 1
		start := i
		for i < len(s) && s[i] >= '0' && s[i] <= '9' {
			if i-start == 9 { return {}, false }
			nanos = nanos*10 + u32(s[i]-'0')
			i += 1
		}
		if i == start { return {}, false }
		for _ in i-start..<9 { nanos *= 10 }
	}
	if i >= len(s) { return {}, false }
	offset := 0
	if s[i] == 'Z' || s[i] == 'z' {
		i += 1
	} else if s[i] == '+' || s[i] == '-' {
		if len(s)-i != 6 || s[i+3] != ':' { return {}, false }
		oh, ok_oh := decimal_part(s, i+1, 2)
		om, ok_om := decimal_part(s, i+4, 2)
		if !ok_oh || !ok_om || oh > 23 || om > 59 { return {}, false }
		offset = oh*3600 + om*60
		if s[i] == '-' { offset = -offset }
		i += 6
	} else { return {}, false }
	if i != len(s) { return {}, false }
	// Gregorian civil date to days since 1970-01-01, with floor division.
	year := y
	if m <= 2 { year -= 1 }
	era := year / 400
	if year < 0 { era = (year-399) / 400 }
	yoe := year - era*400
	mp := m - 3
	if m <= 2 { mp = m + 9 }
	doy := (153*mp+2)/5 + d-1
	doe := yoe*365 + yoe/4 - yoe/100 + doy
	days := era*146097 + doe - 719468
	return {i64(days)*86400 + i64(h*3600+minute*60+sec-offset), nanos}, true
}

@(private)
decimal_part :: proc(s: string, start, count: int) -> (int, bool) {
	value := 0
	for i in start..<start+count {
		if s[i] < '0' || s[i] > '9' { return 0, false }
		value = value*10 + int(s[i]-'0')
	}
	return value, true
}
