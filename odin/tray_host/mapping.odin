package tray_host

import "core:strings"
import si "gekko:status_item"
import tm "../tray_model"
import p "portable"

// Maps a validated projection to public Gekko records. Requires the media
// extension (`si.Image_Pair`, `Spec.images`, `Row.images`); there is no
// substitute and no single-scale path. The produced descriptors reference the
// model's pixel buffers: they are valid only for the synchronous facade call
// that copies them.

@(private = "package")
icon_of :: proc(px: []u8, w, h: u32, template: bool, scale: f64) -> si.Icon {
	return si.Icon{width = w, height = h, scale = scale, pixels = px, template = template}
}

@(private = "package")
pair_of :: proc(im: tm.Image) -> si.Image_Pair {
	if p.image_absent(im) {
		return si.Image_Pair{}
	}
	return si.Image_Pair {
		one = icon_of(im.px1, im.w1, im.h1, im.template, 1.0),
		two = icon_of(im.px2, im.w2, im.h2, im.template, 2.0),
	}
}

// `rows` and `secs` are caller stack storage for the duration of the call. The
// view must already have passed `p.check_view`. Spec.icon stays zero. Rows are
// compacted in source order; ids keep numeric_id(original entry index). A
// separator is emitted only between two published rows.
@(private = "package")
map_spec :: proc(v: tm.View, rows: ^[p.MAX_ROWS]si.Row, secs: ^[1]si.Section) -> si.Spec {
	n := 0
	pending := false
	primary_id: u64
	for e, i in v.entries {
		if e.kind == .Separator {
			pending = n > 0
			continue
		}
		if !p.published(e.id) {continue}
		if pending {
			rows[n] = si.Row{kind = .Separator}
			n += 1
			pending = false
		}
		title := e.label
		if e.id == "open_settings" {title = "Settings…"}
		imgs := pair_of(e.image)
		if !ODIN_TEST && strings.has_prefix(e.id, "vendor_gauge_") && strings.has_suffix(e.id, "_credit") {
			imgs = {}
			title = strings.trim_left_space(title)
		}
		id := p.numeric_id(i)
		if e.id == "open_dashboard" {primary_id = id}
		rows[n] = si.Row{kind = .Action, id = id, title = title, enabled = e.enabled, images = imgs, keep_open = (e.id == "refresh")}
		n += 1
	}
	secs[0] = si.Section {
		rows = rows[:n],
	}
	return si.Spec{
		title             = v.title,
		tooltip           = v.tooltip,
		sections          = secs[:],
		images            = pair_of(v.strip),
		popover           = !ODIN_TEST,
		primary_action_id = primary_id if !ODIN_TEST else 0,
	}
}
