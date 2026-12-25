package clay

@(private)
_space_char_str := " "

@(private)
_space_char :: #force_inline proc "contextless" () -> StringSlice {
	p := raw_data(_space_char_str)
	return StringSlice{length = 1, chars = p, baseChars = p}
}

@(private)
_add_measured_word :: proc "contextless" (
	word: _MeasuredWord,
	previous_word: ^_MeasuredWord,
) -> ^_MeasuredWord {
	ctx := GetCurrentContext()
	if ctx.measuredWordsFreeList.length > 0 {
		new_item_index := _array_get_value(
			&ctx.measuredWordsFreeList,
			ctx.measuredWordsFreeList.length - 1,
		)
		ctx.measuredWordsFreeList.length -= 1
		_array_set(&ctx.measuredWords, new_item_index, word)
		previous_word.next = new_item_index
		return _array_get(&ctx.measuredWords, new_item_index)
	}
	previous_word.next = ctx.measuredWords.length
	return _array_add(&ctx.measuredWords, word)
}

@(private)
_measure_text_cached :: proc "contextless" (
	text: ^String,
	config: ^TextElementConfig,
) -> ^_MeasureTextCacheItem {
	ctx := GetCurrentContext()
	if _measure_text == nil {
		if !ctx.booleanWarnings.textMeasurementFunctionNotSet {
			ctx.booleanWarnings.textMeasurementFunctionNotSet = true
			_report_error(
				ctx,
				.TextMeasurementFunctionNotProvided,
				"Clay's internal MeasureText function is null. You may have forgotten to call Clay_SetMeasureTextFunction(), or passed a NULL function pointer by mistake.",
			)
		}
		return &_measure_text_cache_item_default
	}

	id := _hash_string_contents_with_config(text, config)
	hash_bucket := id % u32(ctx.maxMeasureTextCacheWordCount / 32)
	element_index_previous: i32 = 0
	element_index := ctx.measureTextHashMap.internalArray[hash_bucket]
	for element_index != 0 {
		hash_entry := _array_get(&ctx.measureTextHashMapInternal, element_index)
		if hash_entry.id == id {
			hash_entry.generation = ctx.generation
			return hash_entry
		}
		if ctx.generation - hash_entry.generation > 2 {
			next_word_index := hash_entry.measuredWordsStartIndex
			for next_word_index != -1 {
				measured_word := _array_get(&ctx.measuredWords, next_word_index)
				_array_add(&ctx.measuredWordsFreeList, next_word_index)
				next_word_index = measured_word.next
			}
			next_index := hash_entry.nextIndex
			_array_set(
				&ctx.measureTextHashMapInternal,
				element_index,
				_MeasureTextCacheItem{measuredWordsStartIndex = -1},
			)
			_array_add(&ctx.measureTextHashMapInternalFreeList, element_index)
			if element_index_previous == 0 {
				ctx.measureTextHashMap.internalArray[hash_bucket] = next_index
			} else {
				previous_hash_entry := _array_get(
					&ctx.measureTextHashMapInternal,
					element_index_previous,
				)
				previous_hash_entry.nextIndex = next_index
			}
			element_index = next_index
		} else {
			element_index_previous = element_index
			element_index = hash_entry.nextIndex
		}
	}

	new_item_index: i32 = 0
	new_cache_item := _MeasureTextCacheItem {
		measuredWordsStartIndex = -1,
		id                      = id,
		generation              = ctx.generation,
	}
	measured: ^_MeasureTextCacheItem = nil
	if ctx.measureTextHashMapInternalFreeList.length > 0 {
		new_item_index = _array_get_value(
			&ctx.measureTextHashMapInternalFreeList,
			ctx.measureTextHashMapInternalFreeList.length - 1,
		)
		ctx.measureTextHashMapInternalFreeList.length -= 1
		_array_set(&ctx.measureTextHashMapInternal, new_item_index, new_cache_item)
		measured = _array_get(&ctx.measureTextHashMapInternal, new_item_index)
	} else {
		if ctx.measureTextHashMapInternal.length == ctx.measureTextHashMapInternal.capacity - 1 {
			if !ctx.booleanWarnings.maxTextMeasureCacheExceeded {
				_report_error(
					ctx,
					.ElementsCapacityExceeded,
					"Clay ran out of capacity while attempting to measure text elements. Try using Clay_SetMaxElementCount() with a higher value.",
				)
				ctx.booleanWarnings.maxTextMeasureCacheExceeded = true
			}
			return &_measure_text_cache_item_default
		}
		measured = _array_add(&ctx.measureTextHashMapInternal, new_cache_item)
		new_item_index = ctx.measureTextHashMapInternal.length - 1
	}

	start: i32 = 0
	end: i32 = 0
	line_width: f32 = 0
	measured_width: f32 = 0
	measured_height: f32 = 0
	space_width := _measure_text(_space_char(), config, ctx.measureTextUserData).width
	temp_word := _MeasuredWord {
		next = -1,
	}
	previous_word := &temp_word
	for end < text.length {
		if ctx.measuredWords.length == ctx.measuredWords.capacity - 1 {
			if !ctx.booleanWarnings.maxTextMeasureCacheExceeded {
				_report_error(
					ctx,
					.TextMeasurementCapacityExceeded,
					"Clay has run out of space in it's internal text measurement cache. Try using Clay_SetMaxMeasureTextCacheWordCount() (default 16384, with 1 unit storing 1 measured word).",
				)
				ctx.booleanWarnings.maxTextMeasureCacheExceeded = true
			}
			return &_measure_text_cache_item_default
		}
		current := text.chars[end]
		if current == ' ' || current == '\n' {
			length := end - start
			dimensions := Dimensions{}
			if length > 0 {
				dimensions = _measure_text(
					StringSlice {
						length = length,
						chars = text.chars[start:],
						baseChars = text.chars,
					},
					config,
					ctx.measureTextUserData,
				)
			}
			measured.minWidth = max(dimensions.width, measured.minWidth)
			measured_height = max(measured_height, dimensions.height)
			if current == ' ' {
				dimensions.width += space_width
				previous_word = _add_measured_word(
					_MeasuredWord {
						startOffset = start,
						length = length + 1,
						width = dimensions.width,
						next = -1,
					},
					previous_word,
				)
				line_width += dimensions.width
			}
			if current == '\n' {
				if length > 0 {
					previous_word = _add_measured_word(
						_MeasuredWord {
							startOffset = start,
							length = length,
							width = dimensions.width,
							next = -1,
						},
						previous_word,
					)
				}
				previous_word = _add_measured_word(
					_MeasuredWord{startOffset = end + 1, length = 0, width = 0, next = -1},
					previous_word,
				)
				line_width += dimensions.width
				measured_width = max(line_width, measured_width)
				measured.containsNewlines = true
				line_width = 0
			}
			start = end + 1
		}
		end += 1
	}
	if end - start > 0 {
		dimensions := _measure_text(
			StringSlice{length = end - start, chars = text.chars[start:], baseChars = text.chars},
			config,
			ctx.measureTextUserData,
		)
		_add_measured_word(
			_MeasuredWord {
				startOffset = start,
				length = end - start,
				width = dimensions.width,
				next = -1,
			},
			previous_word,
		)
		line_width += dimensions.width
		measured_height = max(measured_height, dimensions.height)
		measured.minWidth = max(dimensions.width, measured.minWidth)
	}
	measured_width = max(line_width, measured_width) - f32(config.letterSpacing)

	measured.measuredWordsStartIndex = temp_word.next
	measured.unwrappedDimensions.width = measured_width
	measured.unwrappedDimensions.height = measured_height

	if element_index_previous != 0 {
		_array_get(&ctx.measureTextHashMapInternal, element_index_previous).nextIndex =
			new_item_index
	} else {
		ctx.measureTextHashMap.internalArray[hash_bucket] = new_item_index
	}
	return measured
}

@(private)
_OpenTextElement :: proc "contextless" (text: String, textConfig: TextElementConfig) {
	ctx := GetCurrentContext()
	if ctx.layoutElements.length == ctx.layoutElements.capacity - 1 ||
	   ctx.booleanWarnings.maxElementsExceeded {
		ctx.booleanWarnings.maxElementsExceeded = true
		return
	}
	parent_element := _get_open_layout_element()

	layout_element := _LayoutElement {
		textConfig    = textConfig,
		isTextElement = true,
	}
	text_element := _array_add(&ctx.layoutElements, layout_element)
	if ctx.openClipElementStack.length > 0 {
		_array_set(
			&ctx.layoutElementClipElementIds,
			ctx.layoutElements.length - 1,
			_array_get_value(&ctx.openClipElementStack, ctx.openClipElementStack.length - 1),
		)
	} else {
		_array_set(&ctx.layoutElementClipElementIds, ctx.layoutElements.length - 1, 0)
	}

	_array_add(&ctx.layoutElementChildrenBuffer, ctx.layoutElements.length - 1)
	text_copy := text
	text_cfg_copy := textConfig
	text_measured := _measure_text_cached(&text_copy, &text_cfg_copy)
	element_id := _hash_number(
		u32(parent_element.children.length) + u32(parent_element.floatingChildrenCount),
		parent_element.id,
	)
	text_element.id = element_id.id
	_add_hash_map_item(element_id, text_element)
	_array_add(&ctx.layoutElementIdStrings, element_id.stringId)
	text_dimensions := Dimensions {
		width  = text_measured.unwrappedDimensions.width,
		height = f32(textConfig.lineHeight) if textConfig.lineHeight > 0 else text_measured.unwrappedDimensions.height,
	}
	text_element.dimensions = text_dimensions
	text_element.minDimensions = Dimensions {
		width  = text_measured.minWidth,
		height = text_dimensions.height,
	}
	text_element.textElementData = _TextElementData {
		text                = text,
		preferredDimensions = text_measured.unwrappedDimensions,
	}
	parent_element.children.length += 1
}

GetMaxMeasureTextCacheWordCount :: proc "contextless" () -> i32 {
	return GetCurrentContext().maxMeasureTextCacheWordCount
}

SetMaxMeasureTextCacheWordCount :: proc "contextless" (maxMeasureTextCacheWordCount: i32) {
	ctx := GetCurrentContext()
	if ctx != nil {
		ctx.maxMeasureTextCacheWordCount = maxMeasureTextCacheWordCount
	} else {
		_default_max_measure_text_word_cache_count = maxMeasureTextCacheWordCount
	}
}

ResetMeasureTextCache :: proc "contextless" () {
	ctx := GetCurrentContext()
	ctx.measureTextHashMapInternal.length = 0
	ctx.measureTextHashMapInternalFreeList.length = 0
	ctx.measureTextHashMap.length = 0
	ctx.measuredWords.length = 0
	ctx.measuredWordsFreeList.length = 0

	for i in 0 ..< ctx.measureTextHashMap.capacity {
		ctx.measureTextHashMap.internalArray[i] = 0
	}
	ctx.measureTextHashMapInternal.length = 1
}
