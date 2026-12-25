package clay

@(private)
_DEBUGVIEW_COLOR_1 :: Color{58, 56, 52, 255}
@(private)
_DEBUGVIEW_COLOR_2 :: Color{62, 60, 58, 255}
@(private)
_DEBUGVIEW_COLOR_3 :: Color{141, 133, 135, 255}
@(private)
_DEBUGVIEW_COLOR_4 :: Color{238, 226, 231, 255}
@(private)
_DEBUGVIEW_COLOR_SELECTED_ROW :: Color{102, 80, 78, 255}

@(private)
_DEBUGVIEW_ROW_HEIGHT :: 30
@(private)
_DEBUGVIEW_OUTER_PADDING :: 10
@(private)
_DEBUGVIEW_INDENT_WIDTH :: 16

@(private)
_debug_view_width: u32 = 400

@(private)
_debug_view_highlight_color := Color{168, 66, 28, 100}

@(private)
_debug_view_text_name_config := TextElementConfig {
	textColor = _DEBUGVIEW_COLOR_4,
	fontSize  = 16,
	wrapMode  = .None,
}

@(private)
_DebugElementConfigTypeLabelConfig :: struct {
	label: String,
	color: Color,
}

@(private)
_DebugElementConfigType :: enum {
	BackgroundColor,
	OverlayColor,
	CornerRadius,
	Text,
	Aspect,
	Image,
	Floating,
	Clip,
	Border,
	Custom,
}

@(private)
_RenderDebugLayoutData :: struct {
	rowCount:                i32,
	selectedElementRowIndex: i32,
}

@(private, rodata)
_DEBUG_CONFIG_LABELS := [_DebugElementConfigType]struct {
	label: string,
	color: Color,
} {
	.BackgroundColor = {"Background", {243, 134, 48, 255}},
	.OverlayColor    = {"Overlay", {142, 129, 206, 255}},
	.CornerRadius    = {"Radius", {239, 148, 157, 255}},
	.Text            = {"Text", {105, 210, 231, 255}},
	.Aspect          = {"Aspect", {101, 149, 194, 255}},
	.Image           = {"Image", {121, 189, 154, 255}},
	.Floating        = {"Floating", {250, 105, 0, 255}},
	.Clip            = {"Scroll", {242, 196, 90, 255}},
	.Border          = {"Border", {108, 91, 123, 255}},
	.Custom          = {"Custom", {11, 72, 107, 255}},
}

@(private)
_debug_get_element_config_type_label :: #force_inline proc "contextless" (
	t: _DebugElementConfigType,
) -> _DebugElementConfigTypeLabelConfig {
	entry := _DEBUG_CONFIG_LABELS[t]
	return {MakeString(entry.label), entry.color}
}

@(private)
_render_element_config_type_label :: proc "contextless" (
	label: String,
	color: Color,
	offscreen: bool,
) {
	bg := color
	bg.a = 90
	if UI()(
	{
		layout = {padding = {8, 8, 2, 2}},
		backgroundColor = bg,
		cornerRadius = CornerRadiusAll(4),
		border = {color = color, width = {1, 1, 1, 1, 0}},
	},
	) {
		_OpenTextElement(
			label,
			{textColor = _DEBUGVIEW_COLOR_3 if offscreen else _DEBUGVIEW_COLOR_4, fontSize = 16},
		)
	}
}

@(private)
_render_debug_layout_elements_list :: proc "contextless" (
	initial_roots_length: i32,
	highlighted_row_index: i32,
) -> _RenderDebugLayoutData {
	ctx := GetCurrentContext()
	dfs_buffer := ctx.reusableElementIndexBuffer
	scroll_view_item_layout_config := LayoutConfig {
		sizing = {height = SizingFixed(_DEBUGVIEW_ROW_HEIGHT)},
		childGap = 6,
		childAlignment = {y = .Center},
	}
	layout_data := _RenderDebugLayoutData{}
	highlighted_element_id: u32 = 0

	for root_index in 0 ..< initial_roots_length {
		dfs_buffer.length = 0
		root := _array_get(&ctx.layoutElementTreeRoots, root_index)
		_array_add(&dfs_buffer, root.layoutElementIndex)
		ctx.treeNodeVisited.internalArray[0] = false
		if root_index > 0 {
			if UI(ID("Clay__DebugView_EmptyRowOuter", u32(root_index)))(
			{
				layout = {
					sizing = {width = SizingGrow({})},
					padding = {left = _DEBUGVIEW_INDENT_WIDTH / 2},
				},
			},
			) {
				if UI(ID("Clay__DebugView_EmptyRow", u32(root_index)))(
				{
					layout = {
						sizing = {
							width = SizingGrow({}),
							height = SizingFixed(_DEBUGVIEW_ROW_HEIGHT),
						},
					},
					border = {color = _DEBUGVIEW_COLOR_3, width = {top = 1}},
				},
				) {}
			}
			layout_data.rowCount += 1
		}
		for dfs_buffer.length > 0 {
			current_element_index := _array_get_value(&dfs_buffer, dfs_buffer.length - 1)
			current_element := _array_get(&ctx.layoutElements, current_element_index)
			if ctx.treeNodeVisited.internalArray[dfs_buffer.length - 1] {
				if !current_element.isTextElement && current_element.children.length > 0 {
					_CloseElement()
					_CloseElement()
					_CloseElement()
				}
				dfs_buffer.length -= 1
				continue
			}

			if current_element.exiting {
				dfs_buffer.length -= 1
				continue
			}

			if highlighted_row_index == layout_data.rowCount {
				if ctx.pointerInfo.state == .PressedThisFrame {
					ctx.debugSelectedElementId = current_element.id
				}
				highlighted_element_id = current_element.id
			}

			ctx.treeNodeVisited.internalArray[dfs_buffer.length - 1] = true
			current_element_data := _get_hash_map_item(current_element.id)
			offscreen := _element_is_offscreen(&current_element_data.boundingBox)
			if ctx.debugSelectedElementId == current_element.id {
				layout_data.selectedElementRowIndex = layout_data.rowCount
			}

			if UI(ID("Clay__DebugView_ElementOuter", current_element.id))(
			{layout = scroll_view_item_layout_config},
			) {
				if !(current_element.isTextElement || current_element.children.length == 0) {
					if UI(ID("Clay__DebugView_CollapseElement", current_element.id))(
					{
						layout = {
							sizing = {SizingFixed(16), SizingFixed(16)},
							childAlignment = {.Center, .Center},
						},
						cornerRadius = CornerRadiusAll(4),
						border = {color = _DEBUGVIEW_COLOR_3, width = {1, 1, 1, 1, 0}},
					},
					) {
						label :=
							"+" if (current_element_data != nil && current_element_data.debugData.collapsed) else "-"
						TextDynamic(label, {textColor = _DEBUGVIEW_COLOR_4, fontSize = 16})
					}
				} else {
					if UI()(
					{
						layout = {
							sizing = {SizingFixed(16), SizingFixed(16)},
							childAlignment = {.Center, .Center},
						},
					},
					) {
						if UI()(
						{
							layout = {sizing = {SizingFixed(8), SizingFixed(8)}},
							backgroundColor = _DEBUGVIEW_COLOR_3,
							cornerRadius = CornerRadiusAll(2),
						},
						) {}
					}
				}

				if current_element_data != nil {
					if current_element_data.debugData.collision {
						if UI()(
						{
							layout = {padding = {8, 8, 2, 2}},
							border = {color = {177, 147, 8, 255}, width = {1, 1, 1, 1, 0}},
						},
						) {
							TextStatic(
								"Duplicate ID",
								{textColor = _DEBUGVIEW_COLOR_3, fontSize = 16},
							)
						}
					}
					if offscreen {
						if UI()(
						{
							layout = {padding = {8, 8, 2, 2}},
							border = {color = _DEBUGVIEW_COLOR_3, width = {1, 1, 1, 1, 0}},
						},
						) {
							TextStatic(
								"Offscreen",
								{textColor = _DEBUGVIEW_COLOR_3, fontSize = 16},
							)
						}
					}
				}

				if current_element_data.elementId.stringId.length > 0 {
					if UI()({}) {
						text_config :=
							TextElementConfig{textColor = _DEBUGVIEW_COLOR_3, fontSize = 16} if offscreen else _debug_view_text_name_config
						_OpenTextElement(current_element_data.elementId.stringId, text_config)
						if current_element_data.elementId.offset != 0 {
							TextStatic(" (", text_config)
							_OpenTextElement(
								_int_to_string(i32(current_element_data.elementId.offset)),
								text_config,
							)
							TextStatic(")", text_config)
						}
					}
				}

				if current_element.isTextElement {
					_render_element_config_type_label(
						MakeString("Text"),
						{105, 210, 231, 255},
						offscreen,
					)
				} else {
					if current_element.config.backgroundColor.a > 0 {
						cfg := _debug_get_element_config_type_label(.BackgroundColor)
						_render_element_config_type_label(cfg.label, cfg.color, offscreen)
					}
					if current_element.config.overlayColor.a > 0 {
						cfg := _debug_get_element_config_type_label(.OverlayColor)
						_render_element_config_type_label(cfg.label, cfg.color, offscreen)
					}
					if current_element.config.cornerRadius != {} {
						cfg := _debug_get_element_config_type_label(.CornerRadius)
						_render_element_config_type_label(cfg.label, cfg.color, offscreen)
					}
					if current_element.config.aspectRatio.aspectRatio != 0 {
						cfg := _debug_get_element_config_type_label(.Aspect)
						_render_element_config_type_label(cfg.label, cfg.color, offscreen)
					}
					if current_element.config.image.imageData != nil {
						cfg := _debug_get_element_config_type_label(.Image)
						_render_element_config_type_label(cfg.label, cfg.color, offscreen)
					}
					if current_element.config.floating.attachTo != .None {
						cfg := _debug_get_element_config_type_label(.Floating)
						_render_element_config_type_label(cfg.label, cfg.color, offscreen)
					}
					if current_element.config.clip.horizontal ||
					   current_element.config.clip.vertical {
						cfg := _debug_get_element_config_type_label(.Clip)
						_render_element_config_type_label(cfg.label, cfg.color, offscreen)
					}
					if _border_has_any_width(&current_element.config.border) {
						cfg := _debug_get_element_config_type_label(.Border)
						_render_element_config_type_label(cfg.label, cfg.color, offscreen)
					}
					if current_element.config.custom.customData != nil {
						cfg := _debug_get_element_config_type_label(.Custom)
						_render_element_config_type_label(cfg.label, cfg.color, offscreen)
					}
				}
			}

			if current_element.isTextElement {
				layout_data.rowCount += 1
				text_element_data := &current_element.textElementData
				raw_text_config :=
					TextElementConfig{textColor = _DEBUGVIEW_COLOR_3, fontSize = 16} if offscreen else _debug_view_text_name_config
				if UI()(
				{
					layout = {
						sizing = {height = SizingFixed(_DEBUGVIEW_ROW_HEIGHT)},
						childAlignment = {y = .Center},
					},
				},
				) {
					if UI()(
					{layout = {sizing = {width = SizingFixed(_DEBUGVIEW_INDENT_WIDTH + 16)}}},
					) {}
					TextStatic("\"", raw_text_config)
					preview :=
						String{length = 40, chars = text_element_data.text.chars} if text_element_data.text.length > 40 else text_element_data.text
					_OpenTextElement(preview, raw_text_config)
					if text_element_data.text.length > 40 {
						TextStatic("...", raw_text_config)
					}
					TextStatic("\"", raw_text_config)
				}
			} else if current_element.children.length > 0 {
				_OpenElement()
				_ = ConfigureOpenElement({layout = {padding = {left = 8}}})
				_OpenElement()
				_ = ConfigureOpenElement(
					{
						layout = {padding = {left = _DEBUGVIEW_INDENT_WIDTH}},
						border = {color = _DEBUGVIEW_COLOR_3, width = {left = 1}},
					},
				)
				_OpenElement()
				_ = ConfigureOpenElement({layout = {layoutDirection = .TopToBottom}})
			}

			layout_data.rowCount += 1
			if !(current_element.isTextElement ||
				   (current_element_data != nil && current_element_data.debugData.collapsed)) {
				for i := i32(current_element.children.length) - 1; i >= 0; i -= 1 {
					_array_add(&dfs_buffer, current_element.children.elements[i])
					ctx.treeNodeVisited.internalArray[dfs_buffer.length - 1] = false
				}
			}
		}
	}

	if ctx.pointerInfo.state == .PressedThisFrame {
		collapse_button_id := _HashString(MakeString("Clay__DebugView_CollapseElement"), 0)
		for i := ctx.pointerOverIds.length - 1; i >= 0; i -= 1 {
			element_id := _element_id_array_get(&ctx.pointerOverIds, i)
			if element_id.baseId == collapse_button_id.baseId {
				highlighted_item := _get_hash_map_item(element_id.offset)
				highlighted_item.debugData.collapsed = !highlighted_item.debugData.collapsed
				break
			}
		}
	}

	if highlighted_element_id != 0 {
		if UI(ID("Clay__DebugView_ElementHighlight"))(
		{
			layout = {sizing = {SizingGrow({}), SizingGrow({})}},
			floating = {
				parentId = highlighted_element_id,
				zIndex = 32767,
				pointerCaptureMode = .Passthrough,
				attachTo = .ElementWithId,
			},
		},
		) {
			if UI(ID("Clay__DebugView_ElementHighlightRectangle"))(
			{
				layout = {sizing = {SizingGrow({}), SizingGrow({})}},
				backgroundColor = _debug_view_highlight_color,
			},
			) {}
		}
	}

	return layout_data
}

@(private)
_render_debug_layout_sizing :: proc "contextless" (
	sizing: SizingAxis,
	info_text_config: TextElementConfig,
) {
	sizing_label := "GROW"
	switch sizing.type {
	case .Fit:
		sizing_label = "FIT"
	case .Percent:
		sizing_label = "PERCENT"
	case .Fixed:
		sizing_label = "FIXED"
	case .Grow:
	}
	TextDynamic(sizing_label, info_text_config)
	if sizing.type == .Grow || sizing.type == .Fit || sizing.type == .Fixed {
		TextStatic("(", info_text_config)
		if sizing.constraints.sizeMinMax.min != 0 {
			TextStatic("min: ", info_text_config)
			_OpenTextElement(
				_int_to_string(i32(sizing.constraints.sizeMinMax.min)),
				info_text_config,
			)
			if sizing.constraints.sizeMinMax.max != _MAXFLOAT {
				TextStatic(", ", info_text_config)
			}
		}
		if sizing.constraints.sizeMinMax.max != _MAXFLOAT {
			TextStatic("max: ", info_text_config)
			_OpenTextElement(
				_int_to_string(i32(sizing.constraints.sizeMinMax.max)),
				info_text_config,
			)
		}
		TextStatic(")", info_text_config)
	} else if sizing.type == .Percent {
		TextStatic("(", info_text_config)
		_OpenTextElement(
			_int_to_string(i32(sizing.constraints.sizePercent * 100)),
			info_text_config,
		)
		TextStatic("%)", info_text_config)
	}
}

@(private)
_debug_view_render_element_config_header :: proc "contextless" (t: _DebugElementConfigType) {
	cfg := _debug_get_element_config_type_label(t)
	bg := cfg.color
	bg.a = 90
	if UI()(
	{
		layout = {padding = {8, 8, 2, 2}},
		backgroundColor = bg,
		cornerRadius = CornerRadiusAll(4),
		border = {color = cfg.color, width = {1, 1, 1, 1, 0}},
	},
	) {
		_OpenTextElement(cfg.label, {textColor = _DEBUGVIEW_COLOR_4, fontSize = 16})
	}
}

@(private)
_render_debug_view_color :: proc "contextless" (color: Color, text_config: TextElementConfig) {
	if UI()({layout = {childAlignment = {y = .Center}}}) {
		TextStatic("{ r: ", text_config)
		_OpenTextElement(_int_to_string(i32(color.r)), text_config)
		TextStatic(", g: ", text_config)
		_OpenTextElement(_int_to_string(i32(color.g)), text_config)
		TextStatic(", b: ", text_config)
		_OpenTextElement(_int_to_string(i32(color.b)), text_config)
		TextStatic(", a: ", text_config)
		_OpenTextElement(_int_to_string(i32(color.a)), text_config)
		TextStatic(" }", text_config)
		if UI()({layout = {sizing = {width = SizingFixed(10)}}}) {}
		if UI()(
		{
			layout = {
				sizing = {
					SizingFixed(_DEBUGVIEW_ROW_HEIGHT - 8),
					SizingFixed(_DEBUGVIEW_ROW_HEIGHT - 8),
				},
			},
			backgroundColor = color,
			cornerRadius = CornerRadiusAll(4),
			border = {color = _DEBUGVIEW_COLOR_4, width = {1, 1, 1, 1, 0}},
		},
		) {}
	}
}

@(private)
_render_debug_view_corner_radius :: proc "contextless" (
	corner_radius: CornerRadius,
	text_config: TextElementConfig,
) {
	if UI()({layout = {childAlignment = {y = .Center}}}) {
		TextStatic("{ topLeft: ", text_config)
		_OpenTextElement(_int_to_string(i32(corner_radius.topLeft)), text_config)
		TextStatic(", topRight: ", text_config)
		_OpenTextElement(_int_to_string(i32(corner_radius.topRight)), text_config)
		TextStatic(", bottomLeft: ", text_config)
		_OpenTextElement(_int_to_string(i32(corner_radius.bottomLeft)), text_config)
		TextStatic(", bottomRight: ", text_config)
		_OpenTextElement(_int_to_string(i32(corner_radius.bottomRight)), text_config)
		TextStatic(" }", text_config)
	}
}

@(private)
_handle_debug_view_close_button_interaction :: proc "c" (
	_: ElementId,
	pointer_info: PointerData,
	_: rawptr,
) {
	if pointer_info.state == .PressedThisFrame {
		_current_context.debugModeEnabled = false
	}
}

@(private, rodata)
_ATTACH_POINT_LABELS := [FloatingAttachPointType]string {
	.LeftTop      = "LEFT_TOP",
	.LeftCenter   = "LEFT_CENTER",
	.LeftBottom   = "LEFT_BOTTOM",
	.CenterTop    = "CENTER_TOP",
	.CenterCenter = "CENTER_CENTER",
	.CenterBottom = "CENTER_BOTTOM",
	.RightTop     = "RIGHT_TOP",
	.RightCenter  = "RIGHT_CENTER",
	.RightBottom  = "RIGHT_BOTTOM",
}

@(private)
_attach_point_label :: #force_inline proc "contextless" (ap: FloatingAttachPointType) -> string {
	return _ATTACH_POINT_LABELS[ap]
}

@(private)
_render_debug_view :: proc "contextless" () {
	ctx := GetCurrentContext()
	close_button_id := _HashString(MakeString("Clay__DebugViewTopHeaderCloseButtonOuter"), 0)
	if ctx.pointerInfo.state == .PressedThisFrame {
		for i in 0 ..< ctx.pointerOverIds.length {
			element_id := _element_id_array_get(&ctx.pointerOverIds, i)
			if element_id.id == close_button_id.id {
				ctx.debugModeEnabled = false
				return
			}
		}
	}

	initial_roots_length := ctx.layoutElementTreeRoots.length
	initial_elements_length := ctx.layoutElements.length
	info_text_config := TextElementConfig {
		textColor = _DEBUGVIEW_COLOR_4,
		fontSize  = 16,
		wrapMode  = .None,
	}
	info_title_config := TextElementConfig {
		textColor = _DEBUGVIEW_COLOR_3,
		fontSize  = 16,
		wrapMode  = .None,
	}
	scroll_id := _HashString(MakeString("Clay__DebugViewOuterScrollPane"), 0)
	scroll_y_offset: f32 = 0
	pointer_in_debug_view := ctx.pointerInfo.position.y < ctx.layoutDimensions.height - 300
	for i in 0 ..< ctx.scrollContainerDatas.length {
		scroll_data := _array_get(&ctx.scrollContainerDatas, i)
		if scroll_data.elementId == scroll_id.id {
			if !ctx.externalScrollHandlingEnabled {
				scroll_y_offset = scroll_data.scrollPosition.y
			} else {
				pointer_in_debug_view =
					ctx.pointerInfo.position.y + scroll_data.scrollPosition.y <
					ctx.layoutDimensions.height - 300
			}
			break
		}
	}
	highlighted_row: i32 =
		i32((ctx.pointerInfo.position.y - scroll_y_offset) / f32(_DEBUGVIEW_ROW_HEIGHT)) - 1 if pointer_in_debug_view else -1
	if ctx.pointerInfo.position.x < ctx.layoutDimensions.width - f32(_debug_view_width) {
		highlighted_row = -1
	}

	layout_data := _RenderDebugLayoutData{}
	if UI(ID("Clay__DebugView"))(
	{
		layout = {
			sizing = {
				SizingFixed(f32(_debug_view_width)),
				SizingFixed(ctx.layoutDimensions.height),
			},
			layoutDirection = .TopToBottom,
		},
		floating = {
			zIndex = 32765,
			attachment = {element = .LeftCenter, parent = .RightCenter},
			attachTo = .Root,
			clipTo = .AttachedParent,
		},
		border = {color = _DEBUGVIEW_COLOR_3, width = {bottom = 1}},
	},
	) {
		if UI()(
		{
			layout = {
				sizing = {SizingGrow({}), SizingFixed(_DEBUGVIEW_ROW_HEIGHT)},
				padding = {_DEBUGVIEW_OUTER_PADDING, _DEBUGVIEW_OUTER_PADDING, 0, 0},
				childAlignment = {y = .Center},
			},
			backgroundColor = _DEBUGVIEW_COLOR_2,
		},
		) {
			TextStatic("Clay Debug Tools", info_text_config)
			if UI()({layout = {sizing = {width = SizingGrow({})}}}) {}
			if UI()(
			{
				layout = {
					sizing = {
						SizingFixed(_DEBUGVIEW_ROW_HEIGHT - 10),
						SizingFixed(_DEBUGVIEW_ROW_HEIGHT - 10),
					},
					childAlignment = {.Center, .Center},
				},
				backgroundColor = {217, 91, 67, 80},
				cornerRadius = CornerRadiusAll(4),
				border = {color = {217, 91, 67, 255}, width = {1, 1, 1, 1, 0}},
			},
			) {
				OnHover(_handle_debug_view_close_button_interaction, nil)
				TextStatic("x", {textColor = _DEBUGVIEW_COLOR_4, fontSize = 16})
			}
		}

		if UI()(
		{
			layout = {sizing = {SizingGrow({}), SizingFixed(1)}},
			backgroundColor = _DEBUGVIEW_COLOR_3,
		},
		) {}

		if UI(scroll_id)(
		{
			layout = {sizing = {SizingGrow({}), SizingGrow({})}},
			clip = {horizontal = true, vertical = true, childOffset = GetScrollOffset()},
		},
		) {
			if UI()(
			{
				layout = {
					sizing = {SizingGrow({}), SizingGrow({})},
					layoutDirection = .TopToBottom,
				},
				backgroundColor = _DEBUGVIEW_COLOR_2 if ((initial_elements_length + initial_roots_length) & 1) == 0 else _DEBUGVIEW_COLOR_1,
			},
			) {
				panel_contents_id := _HashString(MakeString("Clay__DebugViewPaneOuter"), 0)
				if UI(panel_contents_id)(
				{
					layout = {sizing = {SizingGrow({}), SizingGrow({})}},
					floating = {
						zIndex = 32766,
						pointerCaptureMode = .Passthrough,
						attachTo = .Parent,
						clipTo = .AttachedParent,
					},
				},
				) {
					if UI()(
					{
						layout = {
							sizing = {SizingGrow({}), SizingGrow({})},
							padding = {_DEBUGVIEW_OUTER_PADDING, _DEBUGVIEW_OUTER_PADDING, 0, 0},
							layoutDirection = .TopToBottom,
						},
					},
					) {
						layout_data = _render_debug_layout_elements_list(
							initial_roots_length,
							highlighted_row,
						)
					}
				}
				content_width :=
					_get_hash_map_item(panel_contents_id.id).layoutElement.dimensions.width
				if UI()(
				{
					layout = {
						sizing = {width = SizingFixed(content_width)},
						layoutDirection = .TopToBottom,
					},
				},
				) {}
				for i in 0 ..< layout_data.rowCount {
					row_color := _DEBUGVIEW_COLOR_2 if (i & 1) == 0 else _DEBUGVIEW_COLOR_1
					if i == layout_data.selectedElementRowIndex {
						row_color = _DEBUGVIEW_COLOR_SELECTED_ROW
					}
					if i == highlighted_row {
						row_color.r *= 1.25
						row_color.g *= 1.25
						row_color.b *= 1.25
					}
					if UI()(
					{
						layout = {
							sizing = {SizingGrow({}), SizingFixed(_DEBUGVIEW_ROW_HEIGHT)},
							layoutDirection = .TopToBottom,
						},
						backgroundColor = row_color,
					},
					) {}
				}
			}
		}

		if UI()(
		{
			layout = {sizing = {width = SizingGrow({}), height = SizingFixed(1)}},
			backgroundColor = _DEBUGVIEW_COLOR_3,
		},
		) {}

		selected_item := _get_hash_map_item(ctx.debugSelectedElementId)
		if selected_item.layoutElement != nil {
			if UI()(
			{
				layout = {
					sizing = {SizingGrow({}), SizingFixed(300)},
					layoutDirection = .TopToBottom,
				},
				backgroundColor = _DEBUGVIEW_COLOR_2,
				clip = {vertical = true, childOffset = GetScrollOffset()},
				border = {color = _DEBUGVIEW_COLOR_3, width = {betweenChildren = 1}},
			},
			) {
				if UI()(
				{
					layout = {
						sizing = {SizingGrow({}), SizingFixed(_DEBUGVIEW_ROW_HEIGHT + 8)},
						padding = {_DEBUGVIEW_OUTER_PADDING, _DEBUGVIEW_OUTER_PADDING, 0, 0},
						childAlignment = {y = .Center},
					},
				},
				) {
					TextStatic("Element Configuration", info_text_config)
					if UI()({layout = {sizing = {width = SizingGrow({})}}}) {}
					if selected_item.elementId.stringId.length != 0 {
						_OpenTextElement(selected_item.elementId.stringId, info_title_config)
						if selected_item.elementId.offset != 0 {
							TextStatic(" (", info_title_config)
							_OpenTextElement(
								_int_to_string(i32(selected_item.elementId.offset)),
								info_title_config,
							)
							TextStatic(")", info_title_config)
						}
					}
				}
				attr_padding := Padding{_DEBUGVIEW_OUTER_PADDING, _DEBUGVIEW_OUTER_PADDING, 8, 8}
				if UI()(
				{layout = {padding = attr_padding, childGap = 8, layoutDirection = .TopToBottom}},
				) {
					if UI()(
					{
						layout = {padding = {8, 8, 2, 2}},
						backgroundColor = {200, 200, 200, 120},
						cornerRadius = CornerRadiusAll(4),
						border = {color = {200, 200, 200, 255}, width = {1, 1, 1, 1, 0}},
					},
					) {
						TextStatic("Layout", {textColor = _DEBUGVIEW_COLOR_4, fontSize = 16})
					}
					TextStatic("Bounding Box", info_title_config)
					if UI()({layout = {layoutDirection = .LeftToRight}}) {
						TextStatic("{ x: ", info_text_config)
						_OpenTextElement(
							_int_to_string(i32(selected_item.boundingBox.x)),
							info_text_config,
						)
						TextStatic(", y: ", info_text_config)
						_OpenTextElement(
							_int_to_string(i32(selected_item.boundingBox.y)),
							info_text_config,
						)
						TextStatic(", width: ", info_text_config)
						_OpenTextElement(
							_int_to_string(i32(selected_item.boundingBox.width)),
							info_text_config,
						)
						TextStatic(", height: ", info_text_config)
						_OpenTextElement(
							_int_to_string(i32(selected_item.boundingBox.height)),
							info_text_config,
						)
						TextStatic(" }", info_text_config)
					}
					if !selected_item.layoutElement.isTextElement {
						TextStatic("Layout Direction", info_title_config)
						layout_cfg := &selected_item.layoutElement.config.layout
						TextDynamic(
							"TOP_TO_BOTTOM" if layout_cfg.layoutDirection == .TopToBottom else "LEFT_TO_RIGHT",
							info_text_config,
						)
						TextStatic("Sizing", info_title_config)
						if UI()({layout = {layoutDirection = .LeftToRight}}) {
							TextStatic("width: ", info_text_config)
							_render_debug_layout_sizing(layout_cfg.sizing.width, info_text_config)
						}
						if UI()({layout = {layoutDirection = .LeftToRight}}) {
							TextStatic("height: ", info_text_config)
							_render_debug_layout_sizing(layout_cfg.sizing.height, info_text_config)
						}
						TextStatic("Padding", info_title_config)
						if UI(ID("Clay__DebugViewElementInfoPadding"))({}) {
							TextStatic("{ left: ", info_text_config)
							_OpenTextElement(
								_int_to_string(i32(layout_cfg.padding.left)),
								info_text_config,
							)
							TextStatic(", right: ", info_text_config)
							_OpenTextElement(
								_int_to_string(i32(layout_cfg.padding.right)),
								info_text_config,
							)
							TextStatic(", top: ", info_text_config)
							_OpenTextElement(
								_int_to_string(i32(layout_cfg.padding.top)),
								info_text_config,
							)
							TextStatic(", bottom: ", info_text_config)
							_OpenTextElement(
								_int_to_string(i32(layout_cfg.padding.bottom)),
								info_text_config,
							)
							TextStatic(" }", info_text_config)
						}
						TextStatic("Child Gap", info_title_config)
						_OpenTextElement(
							_int_to_string(i32(layout_cfg.childGap)),
							info_text_config,
						)
						TextStatic("Child Alignment", info_title_config)
						if UI()({layout = {layoutDirection = .LeftToRight}}) {
							TextStatic("{ x: ", info_text_config)
							align_x := "LEFT"
							switch layout_cfg.childAlignment.x {
							case .Center:
								align_x = "CENTER"
							case .Right:
								align_x = "RIGHT"
							case .Left:
							}
							TextDynamic(align_x, info_text_config)
							TextStatic(", y: ", info_text_config)
							align_y := "TOP"
							switch layout_cfg.childAlignment.y {
							case .Center:
								align_y = "CENTER"
							case .Bottom:
								align_y = "BOTTOM"
							case .Top:
							}
							TextDynamic(align_y, info_text_config)
							TextStatic(" }", info_text_config)
						}
					}
				}

				if selected_item.layoutElement.isTextElement {
					text_cfg := &selected_item.layoutElement.textConfig
					if UI()(
					{
						layout = {
							padding = attr_padding,
							childGap = 8,
							layoutDirection = .TopToBottom,
						},
					},
					) {
						_debug_view_render_element_config_header(.Text)
						TextStatic("Font Size", info_title_config)
						_OpenTextElement(_int_to_string(i32(text_cfg.fontSize)), info_text_config)
						TextStatic("Font ID", info_title_config)
						_OpenTextElement(_int_to_string(i32(text_cfg.fontId)), info_text_config)
						TextStatic("Line Height", info_title_config)
						if text_cfg.lineHeight == 0 {
							TextStatic("auto", info_text_config)
						} else {
							_OpenTextElement(
								_int_to_string(i32(text_cfg.lineHeight)),
								info_text_config,
							)
						}
						TextStatic("Letter Spacing", info_title_config)
						_OpenTextElement(
							_int_to_string(i32(text_cfg.letterSpacing)),
							info_text_config,
						)
						TextStatic("Wrap Mode", info_title_config)
						wrap_mode := "WORDS"
						switch text_cfg.wrapMode {
						case .None:
							wrap_mode = "NONE"
						case .Newlines:
							wrap_mode = "NEWLINES"
						case .Words:
						}
						TextDynamic(wrap_mode, info_text_config)
						TextStatic("Text Alignment", info_title_config)
						text_align := "LEFT"
						switch text_cfg.textAlignment {
						case .Center:
							text_align = "CENTER"
						case .Right:
							text_align = "RIGHT"
						case .Left:
						}
						TextDynamic(text_align, info_text_config)
						TextStatic("Text Color", info_title_config)
						_render_debug_view_color(text_cfg.textColor, info_text_config)
					}
				} else {
					if UI(ID("Clay__DebugViewElementInfoSharedBody"))(
					{
						layout = {
							padding = attr_padding,
							childGap = 8,
							layoutDirection = .TopToBottom,
						},
					},
					) {
						label_cfg := _debug_get_element_config_type_label(.BackgroundColor)
						bg := label_cfg.color
						bg.a = 90
						if UI()(
						{
							layout = {padding = {8, 8, 2, 2}},
							backgroundColor = bg,
							cornerRadius = CornerRadiusAll(4),
							border = {color = label_cfg.color, width = {1, 1, 1, 1, 0}},
						},
						) {
							TextStatic(
								"Color & Radius",
								{textColor = _DEBUGVIEW_COLOR_4, fontSize = 16},
							)
						}
						if selected_item.layoutElement.config.backgroundColor.a > 0 {
							TextStatic("Background Color", info_title_config)
							_render_debug_view_color(
								selected_item.layoutElement.config.backgroundColor,
								info_text_config,
							)
						}
						if selected_item.layoutElement.config.cornerRadius != {} {
							TextStatic("Corner Radius", info_title_config)
							_render_debug_view_corner_radius(
								selected_item.layoutElement.config.cornerRadius,
								info_text_config,
							)
						}
						if selected_item.layoutElement.config.overlayColor.a > 0 {
							TextStatic("Overlay Color", info_title_config)
							_render_debug_view_color(
								selected_item.layoutElement.config.overlayColor,
								info_text_config,
							)
						}
					}

					if selected_item.layoutElement.config.aspectRatio.aspectRatio > 0 {
						aspect_cfg := &selected_item.layoutElement.config.aspectRatio
						if UI(ID("Clay__DebugViewElementInfoAspectRatioBody"))(
						{
							layout = {
								padding = attr_padding,
								childGap = 8,
								layoutDirection = .TopToBottom,
							},
						},
						) {
							_debug_view_render_element_config_header(.Aspect)
							TextStatic("Aspect Ratio", info_title_config)
							if UI(ID("Clay__DebugViewElementInfoAspectRatio"))({}) {
								_OpenTextElement(
									_int_to_string(i32(aspect_cfg.aspectRatio)),
									info_text_config,
								)
								TextStatic(".", info_text_config)
								frac :=
									(aspect_cfg.aspectRatio - f32(i32(aspect_cfg.aspectRatio))) *
									100
								if i32(frac) < 10 {
									TextStatic("0", info_text_config)
								}
								_OpenTextElement(_int_to_string(i32(frac)), info_text_config)
							}
						}
					}

					if selected_item.layoutElement.config.image.imageData != nil {
						image_cfg := &selected_item.layoutElement.config.image
						aspect_cfg := AspectRatioElementConfig {
							aspectRatio = 1,
						}
						if selected_item.layoutElement.config.aspectRatio.aspectRatio > 0 {
							aspect_cfg = selected_item.layoutElement.config.aspectRatio
						}
						if UI(ID("Clay__DebugViewElementInfoImageBody"))(
						{
							layout = {
								padding = attr_padding,
								childGap = 8,
								layoutDirection = .TopToBottom,
							},
						},
						) {
							_debug_view_render_element_config_header(.Image)
							TextStatic("Preview", info_title_config)
							if UI()(
							{
								layout = {
									sizing = {
										width = SizingGrow({64, 128}),
										height = SizingGrow({64, 128}),
									},
								},
								aspectRatio = aspect_cfg,
								image = image_cfg^,
							},
							) {}
						}
					}

					if selected_item.layoutElement.config.floating.attachTo != .None {
						floating_cfg := &selected_item.layoutElement.config.floating
						if UI()(
						{
							layout = {
								padding = attr_padding,
								childGap = 8,
								layoutDirection = .TopToBottom,
							},
						},
						) {
							_debug_view_render_element_config_header(.Floating)
							TextStatic("Offset", info_title_config)
							if UI()({layout = {layoutDirection = .LeftToRight}}) {
								TextStatic("{ x: ", info_text_config)
								_OpenTextElement(
									_int_to_string(i32(floating_cfg.offset.x)),
									info_text_config,
								)
								TextStatic(", y: ", info_text_config)
								_OpenTextElement(
									_int_to_string(i32(floating_cfg.offset.y)),
									info_text_config,
								)
								TextStatic(" }", info_text_config)
							}
							TextStatic("Expand", info_title_config)
							if UI()({layout = {layoutDirection = .LeftToRight}}) {
								TextStatic("{ width: ", info_text_config)
								_OpenTextElement(
									_int_to_string(i32(floating_cfg.expand.width)),
									info_text_config,
								)
								TextStatic(", height: ", info_text_config)
								_OpenTextElement(
									_int_to_string(i32(floating_cfg.expand.height)),
									info_text_config,
								)
								TextStatic(" }", info_text_config)
							}
							TextStatic("z-index", info_title_config)
							_OpenTextElement(
								_int_to_string(i32(floating_cfg.zIndex)),
								info_text_config,
							)
							TextStatic("Parent", info_title_config)
							hash_item := _get_hash_map_item(floating_cfg.parentId)
							_OpenTextElement(hash_item.elementId.stringId, info_text_config)
							TextStatic("Attach Points", info_title_config)
							if UI()({layout = {layoutDirection = .LeftToRight}}) {
								TextStatic("{ element: ", info_text_config)
								TextDynamic(
									_attach_point_label(floating_cfg.attachment.element),
									info_text_config,
								)
								TextStatic(", parent: ", info_text_config)
								TextDynamic(
									_attach_point_label(floating_cfg.attachment.parent),
									info_text_config,
								)
								TextStatic(" }", info_text_config)
							}
							TextStatic("Pointer Capture Mode", info_title_config)
							TextDynamic(
								"PASSTHROUGH" if floating_cfg.pointerCaptureMode == .Passthrough else "NONE",
								info_text_config,
							)
							TextStatic("Attach To", info_title_config)
							attach_to := "NONE"
							switch floating_cfg.attachTo {
							case .Parent:
								attach_to = "PARENT"
							case .ElementWithId:
								attach_to = "ELEMENT_WITH_ID"
							case .Root:
								attach_to = "ROOT"
							case .None:
							}
							TextDynamic(attach_to, info_text_config)
							TextStatic("Clip To", info_title_config)
							TextDynamic(
								"NONE" if floating_cfg.clipTo == .None else "ATTACHED_PARENT",
								info_text_config,
							)
						}
					}

					clip_cfg := &selected_item.layoutElement.config.clip
					if clip_cfg.horizontal || clip_cfg.vertical {
						if UI()(
						{
							layout = {
								padding = attr_padding,
								childGap = 8,
								layoutDirection = .TopToBottom,
							},
						},
						) {
							_debug_view_render_element_config_header(.Clip)
							TextStatic("Vertical", info_title_config)
							TextDynamic("true" if clip_cfg.vertical else "false", info_text_config)
							TextStatic("Horizontal", info_title_config)
							TextDynamic(
								"true" if clip_cfg.horizontal else "false",
								info_text_config,
							)
						}
					}

					border_cfg := &selected_item.layoutElement.config.border
					if _border_has_any_width(border_cfg) {
						if UI(ID("Clay__DebugViewElementInfoBorderBody"))(
						{
							layout = {
								padding = attr_padding,
								childGap = 8,
								layoutDirection = .TopToBottom,
							},
						},
						) {
							_debug_view_render_element_config_header(.Border)
							TextStatic("Border Widths", info_title_config)
							if UI()({layout = {layoutDirection = .LeftToRight}}) {
								TextStatic("{ left: ", info_text_config)
								_OpenTextElement(
									_int_to_string(i32(border_cfg.width.left)),
									info_text_config,
								)
								TextStatic(", right: ", info_text_config)
								_OpenTextElement(
									_int_to_string(i32(border_cfg.width.right)),
									info_text_config,
								)
								TextStatic(", top: ", info_text_config)
								_OpenTextElement(
									_int_to_string(i32(border_cfg.width.top)),
									info_text_config,
								)
								TextStatic(", bottom: ", info_text_config)
								_OpenTextElement(
									_int_to_string(i32(border_cfg.width.bottom)),
									info_text_config,
								)
								TextStatic(" }", info_text_config)
							}
							TextStatic("Border Color", info_title_config)
							_render_debug_view_color(border_cfg.color, info_text_config)
						}
					}
				}
			}
		} else {
			if UI(ID("Clay__DebugViewWarningsScrollPane"))(
			{
				layout = {
					sizing = {SizingGrow({}), SizingFixed(300)},
					childGap = 6,
					layoutDirection = .TopToBottom,
				},
				backgroundColor = _DEBUGVIEW_COLOR_2,
				clip = {horizontal = true, vertical = true, childOffset = GetScrollOffset()},
			},
			) {
				warning_cfg := TextElementConfig {
					textColor = _DEBUGVIEW_COLOR_4,
					fontSize  = 16,
					wrapMode  = .None,
				}
				if UI(ID("Clay__DebugViewWarningItemHeader"))(
				{
					layout = {
						sizing = {height = SizingFixed(_DEBUGVIEW_ROW_HEIGHT)},
						padding = {_DEBUGVIEW_OUTER_PADDING, _DEBUGVIEW_OUTER_PADDING, 0, 0},
						childGap = 8,
						childAlignment = {y = .Center},
					},
				},
				) {
					TextStatic("Warnings", warning_cfg)
				}
				if UI(ID("Clay__DebugViewWarningsTopBorder"))(
				{
					layout = {sizing = {width = SizingGrow({}), height = SizingFixed(1)}},
					backgroundColor = {200, 200, 200, 255},
				},
				) {}
				prev_warnings_len := ctx.warnings.length
				for i in 0 ..< prev_warnings_len {
					warning := ctx.warnings.internalArray[i]
					if UI(ID("Clay__DebugViewWarningItem", u32(i)))(
					{
						layout = {
							sizing = {height = SizingFixed(_DEBUGVIEW_ROW_HEIGHT)},
							padding = {_DEBUGVIEW_OUTER_PADDING, _DEBUGVIEW_OUTER_PADDING, 0, 0},
							childGap = 8,
							childAlignment = {y = .Center},
						},
					},
					) {
						_OpenTextElement(warning.baseMessage, warning_cfg)
						if warning.dynamicMessage.length > 0 {
							_OpenTextElement(warning.dynamicMessage, warning_cfg)
						}
					}
				}
			}
		}
	}
}

SetDebugModeEnabled :: proc "contextless" (enabled: bool) {
	GetCurrentContext().debugModeEnabled = enabled
}

IsDebugModeEnabled :: proc "contextless" () -> bool {
	return GetCurrentContext().debugModeEnabled
}
