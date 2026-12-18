package main

// Content-addressed sprite cache for label bitmaps. A sprite is reused only when
// the rasterized bitmap (bytes, geometry and scale) is identical. Entries a frame
// does not use are handed to Retire after that frame was encoded, because a
// submitted frame may still read them. Entries uploaded by a frame that fails
// before submission are destroyed immediately.

import "core:bytes"
import text "../../../vendor/gekko/text"

Cached :: struct {
	sprite:  ^text.Sprite,
	pixels:  []byte,
	stride:  int,
	width:   int,
	height:  int,
	left:    int,
	top:     int,
	scale:   [2]f64,
	used:    bool, // referenced by the frame being built
	fresh:   bool, // uploaded by the frame being built, never submitted
}

Cache :: struct {
	items: [dynamic]Cached,
}

cached_free :: proc(c: ^Cached) {
	default_release(c.sprite)
	delete(c.pixels)
	c^ = {}
}

cache_begin :: proc(c: ^Cache) {
	for &it in c.items {
		it.used = false
		it.fresh = false
	}
}

cached_matches :: proc(it: ^Cached, bm: ^text.Bitmap) -> bool {
	return(
		it.stride == bm.stride &&
		it.width == bm.width &&
		it.height == bm.height &&
		it.left == bm.left &&
		it.top == bm.top &&
		it.scale == bm.scale &&
		bytes.equal(it.pixels, bm.pixels) \
	)
}

// Look up or upload the sprite for `bm`. The bitmap stays owned by the caller.
cache_get :: proc(c: ^Cache, painter: ^text.Painter, bm: ^text.Bitmap) -> (sp: ^text.Sprite, ok: bool) {
	for &it in c.items {
		if cached_matches(&it, bm) {
			it.used = true
			return it.sprite, true
		}
	}
	pix, perr := make([]byte, len(bm.pixels))
	if perr != nil {
		return nil, false
	}
	copy(pix, bm.pixels)
	sp = new(text.Sprite)
	if text.upload(sp, painter, bm) != .None {
		free(sp)
		delete(pix)
		return nil, false
	}
	_, aerr := append(
		&c.items,
		Cached {
			sprite = sp,
			pixels = pix,
			stride = bm.stride,
			width = bm.width,
			height = bm.height,
			left = bm.left,
			top = bm.top,
			scale = bm.scale,
			used = true,
			fresh = true,
		},
	)
	if aerr != nil {
		default_release(sp)
		delete(pix)
		return nil, false
	}
	return sp, true
}

// The frame was encoded: unused entries go to retirement (capacity was reserved
// for len(items) before encoding), fresh entries become submitted.
cache_commit :: proc(c: ^Cache, r: ^Retire) {
	for i := len(c.items) - 1; i >= 0; i -= 1 {
		it := &c.items[i]
		if it.used {
			it.fresh = false
			continue
		}
		retire_add(r, it.sprite)
		delete(it.pixels)
		ordered_remove(&c.items, i)
	}
}

// The frame failed before submission: drop what it uploaded, keep the rest.
cache_abort :: proc(c: ^Cache) {
	for i := len(c.items) - 1; i >= 0; i -= 1 {
		if c.items[i].fresh {
			cached_free(&c.items[i])
			ordered_remove(&c.items, i)
		}
	}
}

// After the window drained: nothing references the sprites any more.
cache_close :: proc(c: ^Cache) {
	for &it in c.items {
		cached_free(&it)
	}
	delete(c.items)
	c.items = nil
}
