package clay

import "base:intrinsics"
import "core:simd"

@(private)
_hash_number :: #force_inline proc "contextless" (offset: u32, seed: u32) -> ElementId {
	hash := seed
	hash += offset + 48
	hash += hash << 10
	hash ~= hash >> 6

	hash += hash << 3
	hash ~= hash >> 11
	hash += hash << 15
	return ElementId{id = hash + 1, offset = offset, baseId = seed}
}

@(private)
_HashString :: #force_inline proc "contextless" (key: String, seed: u32) -> ElementId {
	hash := seed
	for i in 0 ..< key.length {
		hash += u32(key.chars[i])
		hash += hash << 10
		hash ~= hash >> 6
	}
	hash += hash << 3
	hash ~= hash >> 11
	hash += hash << 15
	return ElementId{id = hash + 1, offset = 0, baseId = hash + 1, stringId = key}
}

@(private)
_HashStringWithOffset :: #force_inline proc "contextless" (
	key: String,
	offset: u32,
	seed: u32,
) -> ElementId {
	base := seed
	for i in 0 ..< key.length {
		base += u32(key.chars[i])
		base += base << 10
		base ~= base >> 6
	}
	hash := base
	hash += offset
	hash += hash << 10
	hash ~= hash >> 6

	hash += hash << 3
	base += base << 3
	hash ~= hash >> 11
	base ~= base >> 11
	hash += hash << 15
	base += base << 15
	return ElementId{id = hash + 1, offset = offset, baseId = base + 1, stringId = key}
}

@(private)
_simd_arx_mix :: #force_inline proc "contextless" (a, b: ^#simd[2]u64) {
	a^ = a^ + b^
	rot := simd.shl(b^, #simd[2]u64{17, 17}) | simd.shr(b^, #simd[2]u64{47, 47})
	b^ = rot ~ a^
}

@(private)
_hash_data :: proc "contextless" (data: [^]u8, length: int) -> u64 {
	v0 := #simd[2]u64{0x6a09e667f3bcc908, 0x6a09e667f3bcc908}
	v1 := #simd[2]u64{0xbb67ae8584caa73b, 0xbb67ae8584caa73b}
	v2 := #simd[2]u64{0x3c6ef372fe94f82b, 0x3c6ef372fe94f82b}
	v3 := #simd[2]u64{0xa54ff53a5f1d36f1, 0xa54ff53a5f1d36f1}

	p := data
	rem := length
	for rem > 0 {
		msg: #simd[2]u64
		if rem >= 16 {
			msg = intrinsics.unaligned_load(cast(^#simd[2]u64)p)
			p = p[16:]
			rem -= 16
		} else {
			buf: [16]u8
			for i in 0 ..< rem {
				buf[i] = p[i]
			}
			msg = intrinsics.unaligned_load(cast(^#simd[2]u64)&buf[0])
			rem = 0
		}
		v0 = v0 ~ msg
		_simd_arx_mix(&v0, &v1)
		_simd_arx_mix(&v2, &v3)
		v0 = v0 + v2
		v1 = v1 + v3
	}

	_simd_arx_mix(&v0, &v1)
	_simd_arx_mix(&v2, &v3)
	v0 = v0 + v2
	v1 = v1 + v3
	v0 = v0 + v1

	res := transmute([2]u64)v0
	return res[0] ~ res[1]
}

@(private)
_hash_string_contents_with_config :: proc "contextless" (
	text: ^String,
	config: ^TextElementConfig,
) -> u32 {
	hash: u32 = 0
	if text.isStaticallyAllocated {
		hash += u32(uintptr(text.chars))
		hash += hash << 10
		hash ~= hash >> 6
		hash += u32(text.length)
		hash += hash << 10
		hash ~= hash >> 6
	} else {
		hash = u32(_hash_data(text.chars, int(text.length)) % u64(max(u32)))
	}

	hash += u32(config.fontId)
	hash += hash << 10
	hash ~= hash >> 6

	hash += u32(config.fontSize)
	hash += hash << 10
	hash ~= hash >> 6

	hash += u32(config.letterSpacing)
	hash += hash << 10
	hash ~= hash >> 6

	hash += hash << 3
	hash ~= hash >> 11
	hash += hash << 15
	return hash + 1
}

@(private)
_add_hash_map_item :: proc "contextless" (
	element_id: ElementId,
	layout_element: ^_LayoutElement,
) -> ^_LayoutElementHashMapItem {
	ctx := GetCurrentContext()
	if ctx.layoutElementsHashMapInternal.length == ctx.layoutElementsHashMapInternal.capacity - 1 {
		if !ctx.booleanWarnings.hashMapCapacityExceeded {
			_report_error(
				ctx,
				.HashMapCapacityExceeded,
				"Clay has run out of space in it's internal element ID hashmap.  Try using Clay_SetMaxElementCount() with a higher value.",
			)
			ctx.booleanWarnings.hashMapCapacityExceeded = true
		}
		return nil
	}
	item := _LayoutElementHashMapItem {
		elementId         = element_id,
		layoutElement     = layout_element,
		nextIndex         = -1,
		generation        = ctx.generation + 1,
		appearedThisFrame = true,
	}
	hash_bucket := element_id.id % u32(ctx.layoutElementsHashMap.capacity)
	hash_item_previous: i32 = -1
	hash_item_index := ctx.layoutElementsHashMap.internalArray[hash_bucket]
	for hash_item_index != -1 {
		hash_item := _array_get(&ctx.layoutElementsHashMapInternal, hash_item_index)
		if hash_item.elementId.id == element_id.id {
			item.nextIndex = hash_item.nextIndex
			if hash_item.generation <= ctx.generation {
				hash_item.appearedThisFrame = hash_item.generation < ctx.generation
				hash_item.elementId = element_id
				hash_item.generation = ctx.generation + 1
				hash_item.layoutElement = layout_element
				hash_item.debugData.collision = false
				hash_item.onHoverFunction = nil
				hash_item.hoverFunctionUserData = nil
			} else {
				_report_error(
					ctx,
					.DuplicateId,
					"An element with this ID was already previously declared during this layout.",
				)
				if ctx.debugModeEnabled {
					hash_item.debugData.collision = true
				}
			}
			return hash_item
		}
		hash_item_previous = hash_item_index
		hash_item_index = hash_item.nextIndex
	}

	index_to_use: i32 = 0
	if ctx.layoutElementsHashMapFreeList.length > 0 {
		index_to_use = _array_get_value(
			&ctx.layoutElementsHashMapFreeList,
			ctx.layoutElementsHashMapFreeList.length - 1,
		)
		ctx.layoutElementsHashMapFreeList.length -= 1
	} else {
		index_to_use = ctx.layoutElementsHashMapInternal.length
	}
	hash_item := _array_set(&ctx.layoutElementsHashMapInternal, index_to_use, item)
	if hash_item_previous != -1 {
		_array_get(&ctx.layoutElementsHashMapInternal, hash_item_previous).nextIndex = index_to_use
	} else {
		ctx.layoutElementsHashMap.internalArray[hash_bucket] = index_to_use
	}
	return hash_item
}

@(private)
_get_hash_map_item :: #force_inline proc "contextless" (id: u32) -> ^_LayoutElementHashMapItem {
	ctx := GetCurrentContext()
	hash_bucket := id % u32(ctx.layoutElementsHashMap.capacity)
	element_index := ctx.layoutElementsHashMap.internalArray[hash_bucket]
	for element_index != -1 {
		hash_entry := _array_get(&ctx.layoutElementsHashMapInternal, element_index)
		if hash_entry.elementId.id == id {
			return hash_entry
		}
		element_index = hash_entry.nextIndex
	}
	return &_layout_element_hash_map_item_default
}
