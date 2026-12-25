package clay

import "base:intrinsics"

@(private)
_layout_config_default: LayoutConfig

@(private)
_layout_element_hash_map_item_default: _LayoutElementHashMapItem

@(private)
_measure_text_cache_item_default: _MeasureTextCacheItem

@(private)
_oob_scratch: _LayoutElement

@(private)
_error_handler_default :: proc "c" (_: ErrorData) {}

@(private, cold)
_report_error :: proc "contextless" (ctx: ^Context, errorType: ErrorType, msg: string) {
	if ctx != nil && ctx.errorHandler.handler != nil {
		ctx.errorHandler.handler(
			ErrorData {
				errorType = errorType,
				errorText = MakeString(msg),
				userData = ctx.errorHandler.userData,
			},
		)
	}
}

@(private, cold)
_report_oob_error :: proc "contextless" () {
	_report_error(
		GetCurrentContext(),
		.InternalError,
		"Clay attempted to make an out of bounds array access. This is an internal error and is likely a bug.",
	)
}

@(private)
_context_allocate_arena :: proc "contextless" (arena: ^Arena) -> ^Context {
	total_size := uintptr(size_of(Context))
	if total_size > uintptr(arena.capacity) {
		return nil
	}
	arena.nextAllocation += total_size
	return cast(^Context)arena.memory
}

@(private)
_array_allocate_arena_raw :: proc "contextless" (
	capacity: i32,
	item_size: uintptr,
	arena: ^Arena,
) -> rawptr {
	total_size := uintptr(capacity) * item_size
	next_alloc_offset := (arena.nextAllocation + 63) & ~uintptr(63)
	if next_alloc_offset + total_size <= uintptr(arena.capacity) {
		arena.nextAllocation = next_alloc_offset + total_size
		if arena.memory == nil {
			return nil
		}
		return rawptr(uintptr(arena.memory) + next_alloc_offset)
	}
	_report_error(
		_current_context,
		.ArenaCapacityExceeded,
		"Clay attempted to allocate memory in its arena, but ran out of capacity. Try increasing the capacity of the arena passed to Clay_Initialize()",
	)
	return nil
}

@(private)
_array_allocate_arena :: proc "contextless" (
	$T: typeid,
	capacity: i32,
	arena: ^Arena,
) -> ClayArray(T) {
	return ClayArray(T) {
		capacity = capacity,
		length = 0,
		internalArray = cast([^]T)_array_allocate_arena_raw(capacity, size_of(T), arena),
	}
}

@(private)
_element_id_array_allocate_arena :: proc "contextless" (
	capacity: i32,
	arena: ^Arena,
) -> ElementIdArray {
	return ElementIdArray {
		capacity = capacity,
		length = 0,
		internalArray = cast([^]ElementId)_array_allocate_arena_raw(
			capacity,
			size_of(ElementId),
			arena,
		),
	}
}

@(private)
_array_get :: #force_inline proc "contextless" (array: ^ClayArray($T), index: i32) -> ^T {
	if intrinsics.expect(u32(index) < u32(array.length), true) {
		return &array.internalArray[index]
	}
	_report_oob_error()
	return cast(^T)&_oob_scratch
}

@(private)
_array_get_value :: #force_inline proc "contextless" (array: ^ClayArray($T), index: i32) -> T {
	if intrinsics.expect(u32(index) < u32(array.length), true) {
		return array.internalArray[index]
	}
	_report_oob_error()
	return {}
}

@(private)
_array_get_check_capacity :: #force_inline proc "contextless" (
	array: ^ClayArray($T),
	index: i32,
) -> ^T {
	if intrinsics.expect(u32(index) < u32(array.capacity), true) {
		return &array.internalArray[index]
	}
	_report_oob_error()
	return cast(^T)&_oob_scratch
}

@(private)
_array_add :: #force_inline proc "contextless" (array: ^ClayArray($T), item: T) -> ^T {
	if intrinsics.expect(array.length < array.capacity, true) {
		idx := array.length
		array.internalArray[idx] = item
		array.length = idx + 1
		return &array.internalArray[idx]
	}
	_report_oob_error()
	return cast(^T)&_oob_scratch
}

@(private)
_array_remove_swapback :: #force_inline proc "contextless" (
	array: ^ClayArray($T),
	index: i32,
) -> T {
	if intrinsics.expect(u32(index) < u32(array.length), true) {
		array.length -= 1
		removed := array.internalArray[index]
		array.internalArray[index] = array.internalArray[array.length]
		return removed
	}
	_report_oob_error()
	return {}
}

@(private)
_array_set :: #force_inline proc "contextless" (
	array: ^ClayArray($T),
	index: i32,
	value: T,
) -> ^T {
	if intrinsics.expect(u32(index) < u32(array.capacity), true) {
		array.internalArray[index] = value
		if index >= array.length {
			array.length = index + 1
		}
		return &array.internalArray[index]
	}
	_report_oob_error()
	return cast(^T)&_oob_scratch
}

@(private)
_array_set_dont_touch_length :: #force_inline proc "contextless" (
	array: ^ClayArray($T),
	index: i32,
	value: T,
) -> ^T {
	if intrinsics.expect(u32(index) < u32(array.capacity), true) {
		array.internalArray[index] = value
		return &array.internalArray[index]
	}
	_report_oob_error()
	return nil
}

@(private)
_element_id_array_get :: #force_inline proc "contextless" (
	array: ^ElementIdArray,
	index: i32,
) -> ^ElementId {
	if intrinsics.expect(u32(index) < u32(array.length), true) {
		return &array.internalArray[index]
	}
	_report_oob_error()
	return cast(^ElementId)&_oob_scratch
}

@(private)
_element_id_array_add :: #force_inline proc "contextless" (
	array: ^ElementIdArray,
	item: ElementId,
) -> ^ElementId {
	if intrinsics.expect(array.length < array.capacity, true) {
		idx := array.length
		array.internalArray[idx] = item
		array.length = idx + 1
		return &array.internalArray[idx]
	}
	_report_oob_error()
	return cast(^ElementId)&_oob_scratch
}

@(private)
_wrapped_text_line_slice_get :: #force_inline proc "contextless" (
	slice: ^_WrappedTextLineSlice,
	index: i32,
) -> ^_WrappedTextLine {
	if intrinsics.expect(u32(index) < u32(slice.length), true) {
		return &slice.internalArray[index]
	}
	_report_oob_error()
	return cast(^_WrappedTextLine)&_oob_scratch
}

@(private)
_initialize_ephemeral_memory :: proc "contextless" (ctx: ^Context) {
	max_element_count := ctx.maxElementCount
	arena := &ctx.internalArena
	arena.nextAllocation = ctx.arenaResetOffset

	ctx.layoutElementChildrenBuffer = _array_allocate_arena(i32, max_element_count, arena)
	ctx.layoutElements = _array_allocate_arena(_LayoutElement, max_element_count, arena)
	ctx.warnings = _array_allocate_arena(_Warning, 100, arena)

	ctx.layoutElementIdStrings = _array_allocate_arena(String, max_element_count, arena)
	ctx.wrappedTextLines = _array_allocate_arena(_WrappedTextLine, max_element_count, arena)
	ctx.layoutElementTreeNodeArray1 = _array_allocate_arena(
		_LayoutElementTreeNode,
		max_element_count,
		arena,
	)
	ctx.layoutElementTreeRoots = _array_allocate_arena(
		_LayoutElementTreeRoot,
		max_element_count,
		arena,
	)
	ctx.layoutElementChildren = _array_allocate_arena(i32, max_element_count, arena)
	ctx.openLayoutElementStack = _array_allocate_arena(i32, max_element_count, arena)
	ctx.renderCommands = _array_allocate_arena(RenderCommand, max_element_count, arena)
	ctx.treeNodeVisited = _array_allocate_arena(bool, max_element_count, arena)
	ctx.treeNodeVisited.length = ctx.treeNodeVisited.capacity
	ctx.openClipElementStack = _array_allocate_arena(i32, max_element_count, arena)
	ctx.reusableElementIndexBuffer = _array_allocate_arena(i32, max_element_count, arena)
	ctx.layoutElementClipElementIds = _array_allocate_arena(i32, max_element_count, arena)
	ctx.dynamicStringData = _array_allocate_arena(u8, max_element_count, arena)
}

@(private)
_initialize_persistent_memory :: proc "contextless" (ctx: ^Context) {
	max_element_count := ctx.maxElementCount
	max_measure_text_cache_word_count := ctx.maxMeasureTextCacheWordCount
	arena := &ctx.internalArena

	ctx.scrollContainerDatas = _array_allocate_arena(_ScrollContainerDataInternal, 100, arena)
	ctx.transitionDatas = _array_allocate_arena(_TransitionDataInternal, 200, arena)
	ctx.layoutElementsHashMapInternal = _array_allocate_arena(
		_LayoutElementHashMapItem,
		max_element_count,
		arena,
	)
	ctx.layoutElementsHashMap = _array_allocate_arena(i32, max_element_count, arena)
	ctx.layoutElementsHashMapFreeList = _array_allocate_arena(i32, max_element_count, arena)
	ctx.measureTextHashMapInternal = _array_allocate_arena(
		_MeasureTextCacheItem,
		max_element_count,
		arena,
	)
	ctx.measureTextHashMapInternalFreeList = _array_allocate_arena(i32, max_element_count, arena)
	ctx.measuredWordsFreeList = _array_allocate_arena(
		i32,
		max_measure_text_cache_word_count,
		arena,
	)
	ctx.measureTextHashMap = _array_allocate_arena(i32, max_element_count, arena)
	ctx.measuredWords = _array_allocate_arena(
		_MeasuredWord,
		max_measure_text_cache_word_count,
		arena,
	)
	ctx.pointerOverIds = _element_id_array_allocate_arena(max_element_count, arena)
	ctx.arenaResetOffset = arena.nextAllocation
}

@(private)
_int_to_string :: proc "contextless" (integer: i32) -> String {
	if integer == 0 {
		return MakeString("0")
	}
	ctx := GetCurrentContext()
	chars := ctx.dynamicStringData.internalArray[ctx.dynamicStringData.length:]
	length: i32 = 0
	val := integer
	sign := integer
	if val < 0 {
		val = -val
	}
	for val > 0 {
		chars[length] = u8(val % 10 + '0')
		length += 1
		val /= 10
	}
	if sign < 0 {
		chars[length] = '-'
		length += 1
	}
	for j, k := i32(0), length - 1; j < k; j, k = j + 1, k - 1 {
		chars[j], chars[k] = chars[k], chars[j]
	}
	ctx.dynamicStringData.length += length
	return String{length = length, chars = chars}
}

MinMemorySize :: proc "contextless" () -> u32 {
	fake_ctx := Context {
		maxElementCount = _default_max_element_count,
		maxMeasureTextCacheWordCount = _default_max_measure_text_word_cache_count,
		internalArena = Arena{capacity = max(uint), memory = nil},
	}
	current_ctx := GetCurrentContext()
	if current_ctx != nil {
		fake_ctx.maxElementCount = current_ctx.maxElementCount
		fake_ctx.maxMeasureTextCacheWordCount = current_ctx.maxMeasureTextCacheWordCount
	}
	_ = _context_allocate_arena(&fake_ctx.internalArena)
	_initialize_persistent_memory(&fake_ctx)
	_initialize_ephemeral_memory(&fake_ctx)
	return u32(fake_ctx.internalArena.nextAllocation) + 128
}

CreateArenaWithCapacityAndMemory :: proc "contextless" (capacity: uint, offset: [^]u8) -> Arena {
	return Arena{capacity = capacity, memory = offset}
}
