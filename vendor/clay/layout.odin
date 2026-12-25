package clay

@(private)
_get_open_layout_element :: #force_inline proc "contextless" () -> ^_LayoutElement {
	ctx := GetCurrentContext()
	return _array_get(
		&ctx.layoutElements,
		_array_get_value(&ctx.openLayoutElementStack, ctx.openLayoutElementStack.length - 1),
	)
}

@(private)
_get_parent_element :: #force_inline proc "contextless" () -> ^_LayoutElement {
	ctx := GetCurrentContext()
	return _array_get(
		&ctx.layoutElements,
		_array_get_value(&ctx.openLayoutElementStack, ctx.openLayoutElementStack.length - 2),
	)
}

@(private)
_border_has_any_width :: #force_inline proc "contextless" (
	border_config: ^BorderElementConfig,
) -> bool {
	return(
		border_config.width.betweenChildren > 0 ||
		border_config.width.left > 0 ||
		border_config.width.right > 0 ||
		border_config.width.top > 0 ||
		border_config.width.bottom > 0 \
	)
}

@(private)
_point_is_inside_rect :: #force_inline proc "contextless" (
	point: Vector2,
	rect: BoundingBox,
) -> bool {
	return(
		point.x >= rect.x &&
		point.x <= rect.x + rect.width &&
		point.y >= rect.y &&
		point.y <= rect.y + rect.height \
	)
}

@(private)
_float_equal :: #force_inline proc "contextless" (left: f32, right: f32) -> bool {
	return abs(left - right) < _EPSILON
}

@(private)
_get_element_sizing :: #force_inline proc "contextless" (
	element: ^_LayoutElement,
	x_axis: bool,
) -> SizingAxis {
	if element.isTextElement {
		return {}
	}
	return element.config.layout.sizing.width if x_axis else element.config.layout.sizing.height
}

@(private)
_update_aspect_ratio_box :: #force_inline proc "contextless" (layout_element: ^_LayoutElement) {
	if layout_element.config.aspectRatio.aspectRatio != 0 {
		if layout_element.dimensions.width == 0 && layout_element.dimensions.height != 0 {
			layout_element.dimensions.width =
				layout_element.dimensions.height * layout_element.config.aspectRatio.aspectRatio
		} else if layout_element.dimensions.width != 0 && layout_element.dimensions.height == 0 {
			layout_element.dimensions.height =
				layout_element.dimensions.width *
				(1.0 / layout_element.config.aspectRatio.aspectRatio)
		}
	}
}

@(private)
_element_index :: #force_inline proc "contextless" (ctx: ^Context, elem: ^_LayoutElement) -> i32 {
	return i32(
		(uintptr(elem) - uintptr(ctx.layoutElements.internalArray)) / size_of(_LayoutElement),
	)
}

_OpenElement :: proc "contextless" () {
	ctx := GetCurrentContext()
	if ctx.layoutElements.length == ctx.layoutElements.capacity - 1 ||
	   ctx.booleanWarnings.maxElementsExceeded {
		ctx.booleanWarnings.maxElementsExceeded = true
		return
	}
	parent_element := _array_get(
		&ctx.layoutElements,
		_array_get_value(&ctx.openLayoutElementStack, ctx.openLayoutElementStack.length - 1),
	)
	offset := u32(parent_element.children.length) + u32(parent_element.floatingChildrenCount)
	_OpenElementWithId(_hash_number(offset, parent_element.id))
}

_OpenElementWithId :: proc "contextless" (id: ElementId) {
	ctx := GetCurrentContext()
	if ctx.layoutElements.length == ctx.layoutElements.capacity - 1 ||
	   ctx.booleanWarnings.maxElementsExceeded {
		ctx.booleanWarnings.maxElementsExceeded = true
		return
	}
	layout_element := _LayoutElement {
		id = id.id,
	}
	open_layout_element := _array_add(&ctx.layoutElements, layout_element)
	_array_add(&ctx.openLayoutElementStack, ctx.layoutElements.length - 1)
	_add_hash_map_item(id, open_layout_element)
	_array_add(&ctx.layoutElementIdStrings, id.stringId)
	if ctx.openClipElementStack.length > 0 {
		_array_set(
			&ctx.layoutElementClipElementIds,
			ctx.layoutElements.length - 1,
			_array_get_value(&ctx.openClipElementStack, ctx.openClipElementStack.length - 1),
		)
	} else {
		_array_set(&ctx.layoutElementClipElementIds, ctx.layoutElements.length - 1, 0)
	}
}

@(private)
_configure_open_element :: proc "contextless" (declaration: ElementDeclaration) {
	ctx := GetCurrentContext()
	open_layout_element := _get_open_layout_element()
	open_layout_element.config = declaration
	if (declaration.layout.sizing.width.type == .Percent &&
		   declaration.layout.sizing.width.constraints.sizePercent > 1) ||
	   (declaration.layout.sizing.height.type == .Percent &&
			   declaration.layout.sizing.height.constraints.sizePercent > 1) {
		_report_error(
			ctx,
			.PercentageOver1,
			"An element was configured with CLAY_SIZING_PERCENT, but the provided percentage value was over 1.0. Clay expects a value between 0 and 1, i.e. 20% is 0.2.",
		)
	}

	if declaration.floating.attachTo != .None {
		floating_config := &open_layout_element.config.floating
		hierarchical_parent := _array_get(
			&ctx.layoutElements,
			_array_get_value(&ctx.openLayoutElementStack, ctx.openLayoutElementStack.length - 2),
		)
		if hierarchical_parent != nil {
			clip_element_id: u32 = 0
			if declaration.floating.attachTo == .Parent {
				floating_config.parentId = hierarchical_parent.id
				if ctx.openClipElementStack.length > 0 {
					clip_element_id = u32(
						_array_get_value(
							&ctx.openClipElementStack,
							ctx.openClipElementStack.length - 1,
						),
					)
				}
			} else if declaration.floating.attachTo == .ElementWithId {
				parent_item := _get_hash_map_item(floating_config.parentId)
				if parent_item == &_layout_element_hash_map_item_default {
					_report_error(
						ctx,
						.FloatingContainerParentNotFound,
						"A floating element was declared with a parentId, but no element with that ID was found.",
					)
				} else {
					clip_element_id = u32(
						_array_get_value(
							&ctx.layoutElementClipElementIds,
							_element_index(ctx, parent_item.layoutElement),
						),
					)
				}
			} else if declaration.floating.attachTo == .Root {
				floating_config.parentId = _HashString(MakeString("Clay__RootContainer"), 0).id
			}
			if declaration.floating.clipTo == .None {
				clip_element_id = 0
			}
			current_element_index := _array_get_value(
				&ctx.openLayoutElementStack,
				ctx.openLayoutElementStack.length - 1,
			)
			_array_set(
				&ctx.layoutElementClipElementIds,
				current_element_index,
				i32(clip_element_id),
			)
			_array_add(&ctx.openClipElementStack, i32(clip_element_id))
			_array_add(
				&ctx.layoutElementTreeRoots,
				_LayoutElementTreeRoot {
					layoutElementIndex = current_element_index,
					parentId = floating_config.parentId,
					clipElementId = clip_element_id,
					zIndex = floating_config.zIndex,
				},
			)
		}
	}

	if declaration.clip.horizontal || declaration.clip.vertical {
		_array_add(&ctx.openClipElementStack, i32(open_layout_element.id))
		scroll_offset: ^_ScrollContainerDataInternal = nil
		for i in 0 ..< ctx.scrollContainerDatas.length {
			mapping := _array_get(&ctx.scrollContainerDatas, i)
			if open_layout_element.id == mapping.elementId {
				scroll_offset = mapping
				scroll_offset.layoutElement = open_layout_element
				scroll_offset.openThisFrame = true
			}
		}
		if scroll_offset == nil {
			scroll_offset = _array_add(
				&ctx.scrollContainerDatas,
				_ScrollContainerDataInternal {
					layoutElement = open_layout_element,
					scrollOrigin = {-1, -1},
					elementId = open_layout_element.id,
					openThisFrame = true,
				},
			)
		}
		if ctx.externalScrollHandlingEnabled && _query_scroll_offset != nil {
			scroll_offset.scrollPosition = _query_scroll_offset(
				scroll_offset.elementId,
				ctx.queryScrollOffsetUserData,
			)
		}
	}

	if declaration.transition.handler != nil {
		transition_data: ^_TransitionDataInternal = nil
		parent_element := _get_parent_element()
		for i in 0 ..< ctx.transitionDatas.length {
			existing_data := _array_get(&ctx.transitionDatas, i)
			if open_layout_element.id == existing_data.elementId {
				if existing_data.state == .Exiting {
					existing_data.state = .Idle
					hash_map_item := _get_hash_map_item(open_layout_element.id)
					hash_map_item.appearedThisFrame = false
				}
				transition_data = existing_data
				transition_data.elementThisFrame = open_layout_element
				if transition_data.parentId != parent_element.id {
					transition_data.reparented = true
				}
				transition_data.parentId = parent_element.id
				transition_data.siblingIndex = u32(parent_element.children.length)
				transition_data.transitionOut = declaration.transition.exit.setFinalState != nil
			}
		}
		if transition_data == nil {
			_array_add(
				&ctx.transitionDatas,
				_TransitionDataInternal {
					elementThisFrame = open_layout_element,
					elementId = open_layout_element.id,
					parentId = parent_element.id,
					siblingIndex = u32(parent_element.children.length),
					transitionOut = declaration.transition.exit.setFinalState != nil,
				},
			)
		}
	}
}

_CloseElement :: proc "contextless" () {
	ctx := GetCurrentContext()
	if ctx.booleanWarnings.maxElementsExceeded {
		return
	}
	open_layout_element := _get_open_layout_element()
	layout_config := &open_layout_element.config.layout
	element_has_clip_horizontal := open_layout_element.config.clip.horizontal
	element_has_clip_vertical := open_layout_element.config.clip.vertical
	if element_has_clip_horizontal ||
	   element_has_clip_vertical ||
	   open_layout_element.config.floating.attachTo != .None {
		ctx.openClipElementStack.length -= 1
	}

	left_right_padding := f32(layout_config.padding.left + layout_config.padding.right)
	top_bottom_padding := f32(layout_config.padding.top + layout_config.padding.bottom)

	open_layout_element.children.elements = ctx.layoutElementChildren.internalArray[ctx.layoutElementChildren.length:]
	if layout_config.layoutDirection == .LeftToRight {
		open_layout_element.dimensions.width = left_right_padding
		open_layout_element.minDimensions.width = left_right_padding
		for i in 0 ..< i32(open_layout_element.children.length) {
			child_index := _array_get_value(
				&ctx.layoutElementChildrenBuffer,
				ctx.layoutElementChildrenBuffer.length -
				i32(open_layout_element.children.length) +
				i,
			)
			child := _array_get(&ctx.layoutElements, child_index)
			open_layout_element.dimensions.width += child.dimensions.width
			open_layout_element.dimensions.height = max(
				open_layout_element.dimensions.height,
				child.dimensions.height + top_bottom_padding,
			)
			if !element_has_clip_horizontal {
				open_layout_element.minDimensions.width += child.minDimensions.width
			}
			if !element_has_clip_vertical {
				open_layout_element.minDimensions.height = max(
					open_layout_element.minDimensions.height,
					child.minDimensions.height + top_bottom_padding,
				)
			}
			_array_add(&ctx.layoutElementChildren, child_index)
		}
		child_gap := f32(
			max(i32(open_layout_element.children.length) - 1, 0) * i32(layout_config.childGap),
		)
		open_layout_element.dimensions.width += child_gap
		if !element_has_clip_horizontal {
			open_layout_element.minDimensions.width += child_gap
		}
	} else if layout_config.layoutDirection == .TopToBottom {
		open_layout_element.dimensions.height = top_bottom_padding
		open_layout_element.minDimensions.height = top_bottom_padding
		for i in 0 ..< i32(open_layout_element.children.length) {
			child_index := _array_get_value(
				&ctx.layoutElementChildrenBuffer,
				ctx.layoutElementChildrenBuffer.length -
				i32(open_layout_element.children.length) +
				i,
			)
			child := _array_get(&ctx.layoutElements, child_index)
			open_layout_element.dimensions.height += child.dimensions.height
			open_layout_element.dimensions.width = max(
				open_layout_element.dimensions.width,
				child.dimensions.width + left_right_padding,
			)
			if !element_has_clip_vertical {
				open_layout_element.minDimensions.height += child.minDimensions.height
			}
			if !element_has_clip_horizontal {
				open_layout_element.minDimensions.width = max(
					open_layout_element.minDimensions.width,
					child.minDimensions.width + left_right_padding,
				)
			}
			_array_add(&ctx.layoutElementChildren, child_index)
		}
		child_gap := f32(
			max(i32(open_layout_element.children.length) - 1, 0) * i32(layout_config.childGap),
		)
		open_layout_element.dimensions.height += child_gap
		if !element_has_clip_vertical {
			open_layout_element.minDimensions.height += child_gap
		}
	}

	ctx.layoutElementChildrenBuffer.length -= i32(open_layout_element.children.length)

	if layout_config.sizing.width.type != .Percent {
		if layout_config.sizing.width.constraints.sizeMinMax.max <= 0 {
			layout_config.sizing.width.constraints.sizeMinMax.max = _MAXFLOAT
		}
		open_layout_element.dimensions.width = clamp(
			open_layout_element.dimensions.width,
			layout_config.sizing.width.constraints.sizeMinMax.min,
			layout_config.sizing.width.constraints.sizeMinMax.max,
		)
		open_layout_element.minDimensions.width = clamp(
			open_layout_element.minDimensions.width,
			layout_config.sizing.width.constraints.sizeMinMax.min,
			layout_config.sizing.width.constraints.sizeMinMax.max,
		)
	} else {
		open_layout_element.dimensions.width = 0
	}

	if layout_config.sizing.height.type != .Percent {
		if layout_config.sizing.height.constraints.sizeMinMax.max <= 0 {
			layout_config.sizing.height.constraints.sizeMinMax.max = _MAXFLOAT
		}
		open_layout_element.dimensions.height = clamp(
			open_layout_element.dimensions.height,
			layout_config.sizing.height.constraints.sizeMinMax.min,
			layout_config.sizing.height.constraints.sizeMinMax.max,
		)
		open_layout_element.minDimensions.height = clamp(
			open_layout_element.minDimensions.height,
			layout_config.sizing.height.constraints.sizeMinMax.min,
			layout_config.sizing.height.constraints.sizeMinMax.max,
		)
	} else {
		open_layout_element.dimensions.height = 0
	}

	_update_aspect_ratio_box(open_layout_element)

	element_is_floating := open_layout_element.config.floating.attachTo != .None

	closing_element_index := _array_remove_swapback(
		&ctx.openLayoutElementStack,
		ctx.openLayoutElementStack.length - 1,
	)

	open_layout_element = _get_open_layout_element()

	if ctx.openLayoutElementStack.length > 1 {
		if element_is_floating {
			open_layout_element.floatingChildrenCount += 1
			return
		}
		open_layout_element.children.length += 1
		_array_add(&ctx.layoutElementChildrenBuffer, closing_element_index)
	}
}

@(private)
_size_containers_along_axis :: proc "contextless" (
	x_axis: bool,
	text_elements_out: ^ClayArray(i32),
	aspect_ratio_elements_out: ^ClayArray(i32),
) {
	ctx := GetCurrentContext()
	bfs_buffer := ctx.layoutElementChildrenBuffer
	resizable_container_buffer := ctx.openLayoutElementStack

	for root_index in 0 ..< ctx.layoutElementTreeRoots.length {
		bfs_buffer.length = 0
		root := _array_get(&ctx.layoutElementTreeRoots, root_index)
		root_element := _array_get(&ctx.layoutElements, root.layoutElementIndex)
		_array_add(&bfs_buffer, root.layoutElementIndex)

		if root_element.config.floating.attachTo != .None {
			floating_element_config := &root_element.config.floating
			parent_item := _get_hash_map_item(floating_element_config.parentId)
			if parent_item != nil && parent_item != &_layout_element_hash_map_item_default {
				parent_layout_element := parent_item.layoutElement
				#partial switch root_element.config.layout.sizing.width.type {
				case .Grow:
					root_element.dimensions.width = parent_layout_element.dimensions.width
				case .Percent:
					root_element.dimensions.width =
						parent_layout_element.dimensions.width *
						root_element.config.layout.sizing.width.constraints.sizePercent
				}
				#partial switch root_element.config.layout.sizing.height.type {
				case .Grow:
					root_element.dimensions.height = parent_layout_element.dimensions.height
				case .Percent:
					root_element.dimensions.height =
						parent_layout_element.dimensions.height *
						root_element.config.layout.sizing.height.constraints.sizePercent
				}
			}
		}

		if root_element.config.layout.sizing.width.type != .Percent {
			root_element.dimensions.width = clamp(
				root_element.dimensions.width,
				root_element.config.layout.sizing.width.constraints.sizeMinMax.min,
				root_element.config.layout.sizing.width.constraints.sizeMinMax.max,
			)
		}
		if root_element.config.layout.sizing.height.type != .Percent {
			root_element.dimensions.height = clamp(
				root_element.dimensions.height,
				root_element.config.layout.sizing.height.constraints.sizeMinMax.min,
				root_element.config.layout.sizing.height.constraints.sizeMinMax.max,
			)
		}

		for i: i32 = 0; i < bfs_buffer.length; i += 1 {
			parent_index := _array_get_value(&bfs_buffer, i)
			parent := _array_get(&ctx.layoutElements, parent_index)
			parent_layout_config := &parent.config.layout
			grow_container_count: i32 = 0
			parent_size := parent.dimensions.width if x_axis else parent.dimensions.height
			parent_padding :=
				f32(parent_layout_config.padding.left + parent_layout_config.padding.right) if x_axis else f32(parent_layout_config.padding.top + parent_layout_config.padding.bottom)
			inner_content_size: f32 = 0
			total_padding_and_child_gaps := parent_padding
			sizing_along_axis :=
				(x_axis && parent_layout_config.layoutDirection == .LeftToRight) ||
				(!x_axis && parent_layout_config.layoutDirection == .TopToBottom)
			resizable_container_buffer.length = 0
			parent_child_gap := f32(parent_layout_config.childGap)
			is_first_child := true

			for child_offset in 0 ..< i32(parent.children.length) {
				child_element_index := parent.children.elements[child_offset]
				child_element := _array_get(&ctx.layoutElements, child_element_index)
				child_sizing := _get_element_sizing(child_element, x_axis)
				child_size :=
					child_element.dimensions.width if x_axis else child_element.dimensions.height

				if text_elements_out != nil && child_element.isTextElement {
					_array_add(text_elements_out, child_element_index)
				} else if child_element.children.length > 0 {
					_array_add(&bfs_buffer, child_element_index)
				}

				if !child_element.isTextElement &&
				   aspect_ratio_elements_out != nil &&
				   child_element.config.aspectRatio.aspectRatio != 0 {
					_array_add(aspect_ratio_elements_out, child_element_index)
				}

				if child_element.exiting {
					continue
				}

				if child_sizing.type != .Percent &&
				   child_sizing.type != .Fixed &&
				   (!child_element.isTextElement || child_element.textConfig.wrapMode == .Words) {
					_array_add(&resizable_container_buffer, child_element_index)
				}

				if sizing_along_axis {
					inner_content_size += 0 if child_sizing.type == .Percent else child_size
					if child_sizing.type == .Grow {
						grow_container_count += 1
					}
					if !is_first_child {
						inner_content_size += parent_child_gap
						total_padding_and_child_gaps += parent_child_gap
					}
				} else {
					inner_content_size = max(child_size, inner_content_size)
				}
				is_first_child = false
			}

			for child_offset in 0 ..< i32(parent.children.length) {
				child_element_index := parent.children.elements[child_offset]
				child_element := _array_get(&ctx.layoutElements, child_element_index)
				child_sizing := _get_element_sizing(child_element, x_axis)
				child_size :=
					&child_element.dimensions.width if x_axis else &child_element.dimensions.height
				if child_sizing.type == .Percent {
					child_size^ =
						(parent_size - total_padding_and_child_gaps) *
						child_sizing.constraints.sizePercent
					if sizing_along_axis {
						inner_content_size += child_size^
					}
					_update_aspect_ratio_box(child_element)
				}
			}

			if sizing_along_axis {
				size_to_distribute := parent_size - parent_padding - inner_content_size
				if size_to_distribute < 0 {
					if (x_axis && parent.config.clip.horizontal) ||
					   (!x_axis && parent.config.clip.vertical) {
						continue
					}
					for size_to_distribute < -_EPSILON && resizable_container_buffer.length > 0 {
						largest: f32 = 0
						second_largest: f32 = 0
						width_to_add := size_to_distribute
						for child_index in 0 ..< resizable_container_buffer.length {
							child := _array_get(
								&ctx.layoutElements,
								_array_get_value(&resizable_container_buffer, child_index),
							)
							child_size :=
								child.dimensions.width if x_axis else child.dimensions.height
							if _float_equal(child_size, largest) {
								continue
							}
							if child_size > largest {
								second_largest = largest
								largest = child_size
							}
							if child_size < largest {
								second_largest = max(second_largest, child_size)
								width_to_add = second_largest - largest
							}
						}

						width_to_add = max(
							width_to_add,
							size_to_distribute / f32(resizable_container_buffer.length),
						)

						for child_index: i32 = 0;
						    child_index < resizable_container_buffer.length;
						    child_index += 1 {
							child := _array_get(
								&ctx.layoutElements,
								_array_get_value(&resizable_container_buffer, child_index),
							)
							child_size :=
								&child.dimensions.width if x_axis else &child.dimensions.height
							min_size :=
								child.minDimensions.width if x_axis else child.minDimensions.height
							previous_width := child_size^
							if _float_equal(child_size^, largest) {
								child_size^ += width_to_add
								if child_size^ <= min_size {
									child_size^ = min_size
									_array_remove_swapback(
										&resizable_container_buffer,
										child_index,
									)
									child_index -= 1
								}
								size_to_distribute -= (child_size^ - previous_width)
							}
						}
					}
				} else if size_to_distribute > 0 && grow_container_count > 0 {
					for child_index: i32 = 0;
					    child_index < resizable_container_buffer.length;
					    child_index += 1 {
						child := _array_get(
							&ctx.layoutElements,
							_array_get_value(&resizable_container_buffer, child_index),
						)
						if _get_element_sizing(child, x_axis).type != .Grow {
							_array_remove_swapback(&resizable_container_buffer, child_index)
							child_index -= 1
						}
					}
					for size_to_distribute > _EPSILON && resizable_container_buffer.length > 0 {
						smallest := _MAXFLOAT
						second_smallest := _MAXFLOAT
						width_to_add := size_to_distribute
						for child_index in 0 ..< resizable_container_buffer.length {
							child := _array_get(
								&ctx.layoutElements,
								_array_get_value(&resizable_container_buffer, child_index),
							)
							child_size :=
								child.dimensions.width if x_axis else child.dimensions.height
							if _float_equal(child_size, smallest) {
								continue
							}
							if child_size < smallest {
								second_smallest = smallest
								smallest = child_size
							}
							if child_size > smallest {
								second_smallest = min(second_smallest, child_size)
								width_to_add = second_smallest - smallest
							}
						}

						width_to_add = min(
							width_to_add,
							size_to_distribute / f32(resizable_container_buffer.length),
						)

						for child_index: i32 = 0;
						    child_index < resizable_container_buffer.length;
						    child_index += 1 {
							child := _array_get(
								&ctx.layoutElements,
								_array_get_value(&resizable_container_buffer, child_index),
							)
							child_size :=
								&child.dimensions.width if x_axis else &child.dimensions.height
							child_sizing := _get_element_sizing(child, x_axis)
							max_size := child_sizing.constraints.sizeMinMax.max
							previous_width := child_size^
							if _float_equal(child_size^, smallest) {
								child_size^ += width_to_add
								if child_size^ >= max_size {
									child_size^ = max_size
									_array_remove_swapback(
										&resizable_container_buffer,
										child_index,
									)
									child_index -= 1
								}
								size_to_distribute -= (child_size^ - previous_width)
							}
						}
					}
				}
			} else {
				for child_offset in 0 ..< resizable_container_buffer.length {
					child_element := _array_get(
						&ctx.layoutElements,
						_array_get_value(&resizable_container_buffer, child_offset),
					)
					child_sizing := _get_element_sizing(child_element, x_axis)
					min_size :=
						child_element.minDimensions.width if x_axis else child_element.minDimensions.height
					child_size :=
						&child_element.dimensions.width if x_axis else &child_element.dimensions.height

					max_size := parent_size - parent_padding
					if (x_axis && parent.config.clip.horizontal) ||
					   (!x_axis && parent.config.clip.vertical) {
						max_size = max(max_size, inner_content_size)
					}
					if child_sizing.type == .Grow {
						child_size^ = min(max_size, child_sizing.constraints.sizeMinMax.max)
					}
					child_size^ = max(min_size, min(child_size^, max_size))
				}
			}
		}
	}
}

@(private)
_add_render_command :: #force_inline proc "contextless" (render_command: RenderCommand) {
	ctx := GetCurrentContext()
	if ctx.renderCommands.length < ctx.renderCommands.capacity - 1 {
		_array_add(&ctx.renderCommands, render_command)
	} else {
		if !ctx.booleanWarnings.maxRenderCommandsExceeded {
			ctx.booleanWarnings.maxRenderCommandsExceeded = true
			_report_error(
				ctx,
				.ElementsCapacityExceeded,
				"Clay ran out of capacity while attempting to create render commands. This is usually caused by a large amount of wrapping text elements while close to the max element capacity. Try using Clay_SetMaxElementCount() with a higher value.",
			)
		}
	}
}

@(private)
_element_is_offscreen :: #force_inline proc "contextless" (bounding_box: ^BoundingBox) -> bool {
	ctx := GetCurrentContext()
	if ctx.disableCulling {
		return false
	}
	return(
		bounding_box.x > ctx.layoutDimensions.width ||
		bounding_box.y > ctx.layoutDimensions.height ||
		bounding_box.x + bounding_box.width < 0 ||
		bounding_box.y + bounding_box.height < 0 \
	)
}

@(private)
_calculate_final_layout :: proc "contextless" (
	use_stored_bounding_boxes: bool,
	generate_render_commands: bool,
) {
	ctx := GetCurrentContext()

	text_elements := ctx.openClipElementStack
	text_elements.length = 0
	aspect_ratio_elements := ctx.reusableElementIndexBuffer
	aspect_ratio_elements.length = 0
	_size_containers_along_axis(true, &text_elements, &aspect_ratio_elements)

	// Wrap text
	for text_element_index in 0 ..< text_elements.length {
		element_idx := _array_get_value(&text_elements, text_element_index)
		container_element := _array_get(&ctx.layoutElements, element_idx)
		text_element_data := &container_element.textElementData
		text_element_data.wrappedLines = _WrappedTextLineSlice {
			length        = 0,
			internalArray = ctx.wrappedTextLines.internalArray[ctx.wrappedTextLines.length:],
		}
		measure_text_cache_item := _measure_text_cached(
			&text_element_data.text,
			&container_element.textConfig,
		)
		line_width: f32 = 0
		line_height :=
			f32(container_element.textConfig.lineHeight) if container_element.textConfig.lineHeight > 0 else text_element_data.preferredDimensions.height
		line_length_chars: i32 = 0
		line_start_offset: i32 = 0
		if !measure_text_cache_item.containsNewlines &&
		   text_element_data.preferredDimensions.width <= container_element.dimensions.width {
			_array_add(
				&ctx.wrappedTextLines,
				_WrappedTextLine {
					dimensions = container_element.dimensions,
					line = text_element_data.text,
				},
			)
			text_element_data.wrappedLines.length += 1
			continue
		}
		space_width :=
			_measure_text(_space_char(), &container_element.textConfig, ctx.measureTextUserData).width
		word_index := measure_text_cache_item.measuredWordsStartIndex
		for word_index != -1 {
			if ctx.wrappedTextLines.length > ctx.wrappedTextLines.capacity - 1 {
				break
			}
			measured_word := _array_get(&ctx.measuredWords, word_index)
			if line_length_chars == 0 &&
			   line_width + measured_word.width > container_element.dimensions.width {
				_array_add(
					&ctx.wrappedTextLines,
					_WrappedTextLine {
						dimensions = {measured_word.width, line_height},
						line = String {
							length = measured_word.length,
							chars = text_element_data.text.chars[measured_word.startOffset:],
						},
					},
				)
				text_element_data.wrappedLines.length += 1
				word_index = measured_word.next
				line_start_offset = measured_word.startOffset + measured_word.length
			} else if measured_word.length == 0 ||
			   line_width + measured_word.width > container_element.dimensions.width {
				final_char_is_space :=
					text_element_data.text.chars[max(line_start_offset + line_length_chars - 1, 0)] ==
					' '
				_array_add(
					&ctx.wrappedTextLines,
					_WrappedTextLine {
						dimensions = {
							line_width + (-space_width if final_char_is_space else 0),
							line_height,
						},
						line = String {
							length = line_length_chars + (-1 if final_char_is_space else 0),
							chars = text_element_data.text.chars[line_start_offset:],
						},
					},
				)
				text_element_data.wrappedLines.length += 1
				if line_length_chars == 0 || measured_word.length == 0 {
					word_index = measured_word.next
				}
				line_width = 0
				line_length_chars = 0
				line_start_offset = measured_word.startOffset
			} else {
				line_width += measured_word.width + f32(container_element.textConfig.letterSpacing)
				line_length_chars += measured_word.length
				word_index = measured_word.next
			}
		}
		if line_length_chars > 0 {
			_array_add(
				&ctx.wrappedTextLines,
				_WrappedTextLine {
					dimensions = {
						line_width - f32(container_element.textConfig.letterSpacing),
						line_height,
					},
					line = String {
						length = line_length_chars,
						chars = text_element_data.text.chars[line_start_offset:],
					},
				},
			)
			text_element_data.wrappedLines.length += 1
		}
		container_element.dimensions.height =
			line_height * f32(text_element_data.wrappedLines.length)
	}

	// Scale vertical heights according to aspect ratio
	for i in 0 ..< aspect_ratio_elements.length {
		aspect_element := _array_get(
			&ctx.layoutElements,
			_array_get_value(&aspect_ratio_elements, i),
		)
		aspect_element.dimensions.height =
			(1.0 / aspect_element.config.aspectRatio.aspectRatio) * aspect_element.dimensions.width
		aspect_element.config.layout.sizing.height.constraints.sizeMinMax.max =
			aspect_element.dimensions.height
	}

	// Propagate effect of text wrapping, aspect scaling etc. on height of parents
	dfs_buffer := ctx.layoutElementTreeNodeArray1
	dfs_buffer.length = 0
	for i in 0 ..< ctx.layoutElementTreeRoots.length {
		root := _array_get(&ctx.layoutElementTreeRoots, i)
		ctx.treeNodeVisited.internalArray[dfs_buffer.length] = false
		_array_add(
			&dfs_buffer,
			_LayoutElementTreeNode {
				layoutElement = _array_get(&ctx.layoutElements, root.layoutElementIndex),
			},
		)
	}
	for dfs_buffer.length > 0 {
		current_element_tree_node := _array_get(&dfs_buffer, dfs_buffer.length - 1)
		current_element := current_element_tree_node.layoutElement
		if !ctx.treeNodeVisited.internalArray[dfs_buffer.length - 1] {
			ctx.treeNodeVisited.internalArray[dfs_buffer.length - 1] = true
			if current_element.isTextElement || current_element.children.length == 0 {
				dfs_buffer.length -= 1
				continue
			}
			for i in 0 ..< i32(current_element.children.length) {
				ctx.treeNodeVisited.internalArray[dfs_buffer.length] = false
				_array_add(
					&dfs_buffer,
					_LayoutElementTreeNode {
						layoutElement = _array_get(
							&ctx.layoutElements,
							current_element.children.elements[i],
						),
					},
				)
			}
			continue
		}
		dfs_buffer.length -= 1

		layout_config := &current_element.config.layout
		if layout_config.layoutDirection == .LeftToRight {
			for j in 0 ..< i32(current_element.children.length) {
				child_element := _array_get(
					&ctx.layoutElements,
					current_element.children.elements[j],
				)
				child_height_with_padding := max(
					child_element.dimensions.height +
					f32(layout_config.padding.top + layout_config.padding.bottom),
					current_element.dimensions.height,
				)
				current_element.dimensions.height = clamp(
					child_height_with_padding,
					layout_config.sizing.height.constraints.sizeMinMax.min,
					layout_config.sizing.height.constraints.sizeMinMax.max,
				)
			}
		} else if layout_config.layoutDirection == .TopToBottom {
			content_height := f32(layout_config.padding.top + layout_config.padding.bottom)
			for j in 0 ..< i32(current_element.children.length) {
				child_element := _array_get(
					&ctx.layoutElements,
					current_element.children.elements[j],
				)
				content_height += child_element.dimensions.height
			}
			content_height += f32(
				max(i32(current_element.children.length) - 1, 0) * i32(layout_config.childGap),
			)
			current_element.dimensions.height = clamp(
				content_height,
				layout_config.sizing.height.constraints.sizeMinMax.min,
				layout_config.sizing.height.constraints.sizeMinMax.max,
			)
		}
	}

	// Calculate sizing along the Y axis
	_size_containers_along_axis(false, nil, nil)

	// Scale horizontal widths according to aspect ratio
	for i in 0 ..< aspect_ratio_elements.length {
		aspect_element := _array_get(
			&ctx.layoutElements,
			_array_get_value(&aspect_ratio_elements, i),
		)
		aspect_element.dimensions.width =
			aspect_element.config.aspectRatio.aspectRatio * aspect_element.dimensions.height
	}

	// Sort tree roots by z-index
	sort_max := ctx.layoutElementTreeRoots.length - 1
	for sort_max > 0 {
		for i in 0 ..< sort_max {
			current := _array_get(&ctx.layoutElementTreeRoots, i)^
			next := _array_get(&ctx.layoutElementTreeRoots, i + 1)^
			if next.zIndex < current.zIndex {
				_array_set(&ctx.layoutElementTreeRoots, i, next)
				_array_set(&ctx.layoutElementTreeRoots, i + 1, current)
			}
		}
		sort_max -= 1
	}

	// Calculate final positions and generate render commands
	ctx.renderCommands.length = 0
	dfs_buffer.length = 0

	for root_index in 0 ..< ctx.layoutElementTreeRoots.length {
		dfs_buffer.length = 0
		root := _array_get(&ctx.layoutElementTreeRoots, root_index)
		root_element := _array_get(&ctx.layoutElements, root.layoutElementIndex)
		root_position := Vector2{}
		parent_hash_map_item := _get_hash_map_item(root.parentId)

		if root_element.config.floating.attachTo != .None && parent_hash_map_item != nil {
			config := &root_element.config.floating
			root_dimensions := root_element.dimensions
			parent_bounding_box := parent_hash_map_item.boundingBox
			target_attach_position := Vector2{}
			switch config.attachment.parent {
			case .LeftTop, .LeftCenter, .LeftBottom:
				target_attach_position.x = parent_bounding_box.x
			case .CenterTop, .CenterCenter, .CenterBottom:
				target_attach_position.x = parent_bounding_box.x + (parent_bounding_box.width / 2)
			case .RightTop, .RightCenter, .RightBottom:
				target_attach_position.x = parent_bounding_box.x + parent_bounding_box.width
			}
			switch config.attachment.element {
			case .LeftTop, .LeftCenter, .LeftBottom:
			case .CenterTop, .CenterCenter, .CenterBottom:
				target_attach_position.x -= root_dimensions.width / 2
			case .RightTop, .RightCenter, .RightBottom:
				target_attach_position.x -= root_dimensions.width
			}
			switch config.attachment.parent {
			case .LeftTop, .RightTop, .CenterTop:
				target_attach_position.y = parent_bounding_box.y
			case .LeftCenter, .CenterCenter, .RightCenter:
				target_attach_position.y = parent_bounding_box.y + (parent_bounding_box.height / 2)
			case .LeftBottom, .CenterBottom, .RightBottom:
				target_attach_position.y = parent_bounding_box.y + parent_bounding_box.height
			}
			switch config.attachment.element {
			case .LeftTop, .RightTop, .CenterTop:
			case .LeftCenter, .CenterCenter, .RightCenter:
				target_attach_position.y -= root_dimensions.height / 2
			case .LeftBottom, .CenterBottom, .RightBottom:
				target_attach_position.y -= root_dimensions.height
			}
			target_attach_position.x += config.offset.x
			target_attach_position.y += config.offset.y
			root_position = target_attach_position
		}

		if root.clipElementId != 0 {
			clip_hash_map_item := _get_hash_map_item(root.clipElementId)
			if clip_hash_map_item != nil &&
			   !_element_is_offscreen(&clip_hash_map_item.boundingBox) {
				if ctx.externalScrollHandlingEnabled {
					if clip_hash_map_item.layoutElement.config.clip.horizontal {
						root_position.x +=
							clip_hash_map_item.layoutElement.config.clip.childOffset.x
					}
					if clip_hash_map_item.layoutElement.config.clip.vertical {
						root_position.y +=
							clip_hash_map_item.layoutElement.config.clip.childOffset.y
					}
				}
				if generate_render_commands {
					_add_render_command(
						RenderCommand {
							boundingBox = clip_hash_map_item.boundingBox,
							userData = nil,
							id = _hash_number(root_element.id, u32(root_element.children.length) + 10).id,
							zIndex = root.zIndex,
							commandType = .ScissorStart,
						},
					)
				}
			}
		}

		_array_add(
			&dfs_buffer,
			_LayoutElementTreeNode {
				layoutElement = root_element,
				position = root_position,
				nextChildOffset = {
					f32(root_element.config.layout.padding.left),
					f32(root_element.config.layout.padding.top),
				},
			},
		)

		ctx.treeNodeVisited.internalArray[0] = false
		for dfs_buffer.length > 0 {
			current_element_tree_node := _array_get(&dfs_buffer, dfs_buffer.length - 1)
			current_element := current_element_tree_node.layoutElement
			layout_config :=
				&_layout_config_default if current_element.isTextElement else &current_element.config.layout
			scroll_offset := Vector2{}

			// DFS returning upwards
			if ctx.treeNodeVisited.internalArray[dfs_buffer.length - 1] {
				if current_element.isTextElement {
					dfs_buffer.length -= 1
					continue
				}
				current_element_data := _get_hash_map_item(current_element.id)
				if generate_render_commands &&
				   !_element_is_offscreen(&current_element_data.boundingBox) {
					close_clip_element := false
					if current_element.config.clip.horizontal ||
					   current_element.config.clip.vertical {
						close_clip_element = true
						for i in 0 ..< ctx.scrollContainerDatas.length {
							mapping := _array_get(&ctx.scrollContainerDatas, i)
							if mapping.layoutElement == current_element {
								scroll_offset = current_element.config.clip.childOffset
								if ctx.externalScrollHandlingEnabled {
									scroll_offset = {}
								}
								break
							}
						}
					}

					if _border_has_any_width(&current_element.config.border) {
						current_element_bounding_box := current_element_data.boundingBox
						border_config := &current_element.config.border
						_add_render_command(
							RenderCommand {
								boundingBox = current_element_bounding_box,
								renderData = {
									border = {
										color = border_config.color,
										cornerRadius = current_element.config.cornerRadius,
										width = border_config.width,
									},
								},
								userData = current_element.config.userData,
								id = _hash_number(current_element.id, u32(current_element.children.length)).id,
								commandType = .Border,
							},
						)
						if border_config.width.betweenChildren > 0 && border_config.color.a > 0 {
							half_gap := f32(layout_config.childGap / 2)
							half_width := f32(border_config.width.betweenChildren / 2)
							border_offset := Vector2 {
								f32(layout_config.padding.left) - half_gap,
								f32(layout_config.padding.top) - half_gap,
							}
							if layout_config.layoutDirection == .LeftToRight {
								for i in 0 ..< i32(current_element.children.length) {
									child_element := _array_get(
										&ctx.layoutElements,
										current_element.children.elements[i],
									)
									if i > 0 {
										_add_render_command(
											RenderCommand {
												boundingBox = {
													current_element_bounding_box.x +
													border_offset.x +
													scroll_offset.x -
													half_width,
													current_element_bounding_box.y +
													scroll_offset.y,
													f32(border_config.width.betweenChildren),
													current_element.dimensions.height,
												},
												renderData = {
													rectangle = {
														backgroundColor = border_config.color,
													},
												},
												userData = current_element.config.userData,
												id = _hash_number(current_element.id, u32(current_element.children.length) + 1 + u32(i)).id,
												commandType = .Rectangle,
											},
										)
									}
									border_offset.x +=
										child_element.dimensions.width +
										f32(layout_config.childGap)
								}
							} else {
								for i in 0 ..< i32(current_element.children.length) {
									child_element := _array_get(
										&ctx.layoutElements,
										current_element.children.elements[i],
									)
									if i > 0 {
										_add_render_command(
											RenderCommand {
												boundingBox = {
													current_element_bounding_box.x +
													scroll_offset.x,
													current_element_bounding_box.y +
													border_offset.y +
													scroll_offset.y -
													half_width,
													current_element.dimensions.width,
													f32(border_config.width.betweenChildren),
												},
												renderData = {
													rectangle = {
														backgroundColor = border_config.color,
													},
												},
												userData = current_element.config.userData,
												id = _hash_number(current_element.id, u32(current_element.children.length) + 1 + u32(i)).id,
												commandType = .Rectangle,
											},
										)
									}
									border_offset.y +=
										child_element.dimensions.height +
										f32(layout_config.childGap)
								}
							}
						}
					}

					if current_element.config.overlayColor.a > 0 {
						_add_render_command(
							RenderCommand {
								userData = current_element.config.userData,
								id = current_element.id,
								zIndex = root.zIndex,
								commandType = .OverlayColorEnd,
							},
						)
					}

					if close_clip_element {
						_add_render_command(
							RenderCommand {
								id = _hash_number(current_element.id, u32(root_element.children.length) + 11).id,
								commandType = .ScissorEnd,
							},
						)
					}
				}

				dfs_buffer.length -= 1
				continue
			}

			// Downwards DFS pass
			ctx.treeNodeVisited.internalArray[dfs_buffer.length - 1] = true
			current_element_bounding_box := BoundingBox {
				current_element_tree_node.position.x,
				current_element_tree_node.position.y,
				current_element.dimensions.width,
				current_element.dimensions.height,
			}
			scroll_container_data: ^_ScrollContainerDataInternal = nil
			if !current_element.isTextElement {
				if use_stored_bounding_boxes && current_element.config.transition.handler != nil {
					found := false
					for j in 0 ..< ctx.transitionDatas.length {
						transition_data := _array_get(&ctx.transitionDatas, j)
						if transition_data.elementId == current_element.id {
							found = true
							if transition_data.state != .Idle {
								if .X in transition_data.activeProperties {
									current_element_bounding_box.x =
										transition_data.currentState.boundingBox.x
								}
								if .Y in transition_data.activeProperties {
									current_element_bounding_box.y =
										transition_data.currentState.boundingBox.y
								}
								if .Width in transition_data.activeProperties {
									current_element_bounding_box.width =
										transition_data.currentState.boundingBox.width
								}
								if .Height in transition_data.activeProperties {
									current_element_bounding_box.height =
										transition_data.currentState.boundingBox.height
								}
							}
							break
						}
					}
					if !found && current_element.config.transition.exit.setFinalState != nil {
						dfs_buffer.length -= 1
						continue
					}
				}

				if current_element.config.floating.attachTo != .None {
					expand := current_element.config.floating.expand
					current_element_bounding_box.x -= expand.width
					current_element_bounding_box.width += expand.width * 2
					current_element_bounding_box.y -= expand.height
					current_element_bounding_box.height += expand.height * 2
				}

				if current_element.config.clip.horizontal || current_element.config.clip.vertical {
					for i in 0 ..< ctx.scrollContainerDatas.length {
						mapping := _array_get(&ctx.scrollContainerDatas, i)
						if mapping.layoutElement == current_element {
							scroll_container_data = mapping
							mapping.boundingBox = current_element_bounding_box
							scroll_offset = current_element.config.clip.childOffset
							if ctx.externalScrollHandlingEnabled {
								scroll_offset = {}
							}
							break
						}
					}
				}
			}

			offscreen := _element_is_offscreen(&current_element_bounding_box)

			if generate_render_commands && !offscreen {
				if current_element.isTextElement {
					text_element_config := &current_element.textConfig
					natural_line_height :=
						current_element.textElementData.preferredDimensions.height
					final_line_height :=
						f32(text_element_config.lineHeight) if text_element_config.lineHeight > 0 else natural_line_height
					line_height_offset := (final_line_height - natural_line_height) / 2
					y_position := line_height_offset
					for line_index in 0 ..< current_element.textElementData.wrappedLines.length {
						wrapped_line := _wrapped_text_line_slice_get(
							&current_element.textElementData.wrappedLines,
							line_index,
						)
						if wrapped_line.line.length == 0 {
							y_position += final_line_height
							continue
						}
						offset :=
							current_element_bounding_box.width - wrapped_line.dimensions.width
						if text_element_config.textAlignment == .Left {
							offset = 0
						}
						if text_element_config.textAlignment == .Center {
							offset /= 2
						}
						_add_render_command(
							RenderCommand {
								boundingBox = {
									current_element_bounding_box.x + offset,
									current_element_bounding_box.y + y_position,
									wrapped_line.dimensions.width,
									wrapped_line.dimensions.height,
								},
								renderData = {
									text = {
										stringContents = StringSlice {
											length = wrapped_line.line.length,
											chars = wrapped_line.line.chars,
											baseChars = current_element.textElementData.text.chars,
										},
										textColor = text_element_config.textColor,
										fontId = text_element_config.fontId,
										fontSize = text_element_config.fontSize,
										letterSpacing = text_element_config.letterSpacing,
										lineHeight = text_element_config.lineHeight,
									},
								},
								userData = text_element_config.userData,
								id = _hash_number(u32(line_index), current_element.id).id,
								zIndex = root.zIndex,
								commandType = .Text,
							},
						)
						y_position += final_line_height
						if !ctx.disableCulling &&
						   (current_element_bounding_box.y + y_position >
								   ctx.layoutDimensions.height) {
							break
						}
					}
				} else {
					if current_element.config.overlayColor.a > 0 {
						_add_render_command(
							RenderCommand {
								renderData = {
									overlayColor = {color = current_element.config.overlayColor},
								},
								userData = current_element.config.userData,
								id = current_element.id,
								zIndex = root.zIndex,
								commandType = .OverlayColorStart,
							},
						)
					}
					if current_element.config.image.imageData != nil {
						_add_render_command(
							RenderCommand {
								boundingBox = current_element_bounding_box,
								renderData = {
									image = {
										backgroundColor = current_element.config.backgroundColor,
										cornerRadius = current_element.config.cornerRadius,
										imageData = current_element.config.image.imageData,
									},
								},
								userData = current_element.config.userData,
								id = current_element.id,
								zIndex = root.zIndex,
								commandType = .Image,
							},
						)
					}
					if current_element.config.custom.customData != nil {
						_add_render_command(
							RenderCommand {
								boundingBox = current_element_bounding_box,
								renderData = {
									custom = {
										backgroundColor = current_element.config.backgroundColor,
										cornerRadius = current_element.config.cornerRadius,
										customData = current_element.config.custom.customData,
									},
								},
								userData = current_element.config.userData,
								id = current_element.id,
								zIndex = root.zIndex,
								commandType = .Custom,
							},
						)
					}
					if current_element.config.clip.horizontal ||
					   current_element.config.clip.vertical {
						_add_render_command(
							RenderCommand {
								boundingBox = current_element_bounding_box,
								renderData = {
									clip = {
										horizontal = current_element.config.clip.horizontal,
										vertical = current_element.config.clip.vertical,
									},
								},
								userData = current_element.config.userData,
								id = current_element.id,
								zIndex = root.zIndex,
								commandType = .ScissorStart,
							},
						)
					}
					if current_element.config.backgroundColor.a > 0 {
						_add_render_command(
							RenderCommand {
								boundingBox = current_element_bounding_box,
								renderData = {
									rectangle = {
										backgroundColor = current_element.config.backgroundColor,
										cornerRadius = current_element.config.cornerRadius,
									},
								},
								userData = current_element.config.userData,
								id = current_element.id,
								zIndex = root.zIndex,
								commandType = .Rectangle,
							},
						)
					}
				}
			}

			hash_map_item := _get_hash_map_item(current_element.id)
			hash_map_item.boundingBox = current_element_bounding_box

			if current_element.isTextElement {
				continue
			}

			// On-axis alignment
			content_size_current := Dimensions{}
			if layout_config.layoutDirection == .LeftToRight {
				for i in 0 ..< i32(current_element.children.length) {
					child_element := _array_get(
						&ctx.layoutElements,
						current_element.children.elements[i],
					)
					if child_element.exiting {
						continue
					}
					content_size_current.width += child_element.dimensions.width
					content_size_current.height = max(
						content_size_current.height,
						child_element.dimensions.height,
					)
				}
				content_size_current.width += f32(
					max(i32(current_element.children.length) - 1, 0) * i32(layout_config.childGap),
				)
				extra_space :=
					current_element.dimensions.width -
					f32(layout_config.padding.left + layout_config.padding.right) -
					content_size_current.width
				switch layout_config.childAlignment.x {
				case .Left:
					extra_space = 0
				case .Center:
					extra_space /= 2
				case .Right:
				}
				extra_space = max(0, extra_space)
				current_element_tree_node.nextChildOffset.x += extra_space
			} else if layout_config.layoutDirection == .TopToBottom {
				for i in 0 ..< i32(current_element.children.length) {
					child_element := _array_get(
						&ctx.layoutElements,
						current_element.children.elements[i],
					)
					if child_element.exiting {
						continue
					}
					content_size_current.width = max(
						content_size_current.width,
						child_element.dimensions.width,
					)
					content_size_current.height += child_element.dimensions.height
				}
				content_size_current.height += f32(
					max(i32(current_element.children.length) - 1, 0) * i32(layout_config.childGap),
				)
				extra_space :=
					current_element.dimensions.height -
					f32(layout_config.padding.top + layout_config.padding.bottom) -
					content_size_current.height
				switch layout_config.childAlignment.y {
				case .Top:
					extra_space = 0
				case .Center:
					extra_space /= 2
				case .Bottom:
				}
				extra_space = max(0, extra_space)
				current_element_tree_node.nextChildOffset.y += extra_space
			}

			if scroll_container_data != nil {
				scroll_container_data.contentSize = Dimensions {
					content_size_current.width +
					f32(layout_config.padding.left + layout_config.padding.right),
					content_size_current.height +
					f32(layout_config.padding.top + layout_config.padding.bottom),
				}
			}

			// Add children to DFS buffer
			dfs_buffer.length += i32(current_element.children.length)
			for i in 0 ..< i32(current_element.children.length) {
				child_element := _array_get(
					&ctx.layoutElements,
					current_element.children.elements[i],
				)
				if layout_config.layoutDirection == .LeftToRight {
					current_element_tree_node.nextChildOffset.y = f32(
						current_element.config.layout.padding.top,
					)
					white_space_around_child :=
						current_element.dimensions.height -
						f32(layout_config.padding.top + layout_config.padding.bottom) -
						child_element.dimensions.height
					switch layout_config.childAlignment.y {
					case .Top:
					case .Center:
						current_element_tree_node.nextChildOffset.y += white_space_around_child / 2
					case .Bottom:
						current_element_tree_node.nextChildOffset.y += white_space_around_child
					}
				} else {
					current_element_tree_node.nextChildOffset.x = f32(
						current_element.config.layout.padding.left,
					)
					white_space_around_child :=
						current_element.dimensions.width -
						f32(layout_config.padding.left + layout_config.padding.right) -
						child_element.dimensions.width
					switch layout_config.childAlignment.x {
					case .Left:
					case .Center:
						current_element_tree_node.nextChildOffset.x += white_space_around_child / 2
					case .Right:
						current_element_tree_node.nextChildOffset.x += white_space_around_child
					}
				}

				child_position := Vector2 {
					current_element_bounding_box.x +
					current_element_tree_node.nextChildOffset.x +
					scroll_offset.x,
					current_element_bounding_box.y +
					current_element_tree_node.nextChildOffset.y +
					scroll_offset.y,
				}

				new_node_index := dfs_buffer.length - 1 - i
				dfs_buffer.internalArray[new_node_index] = _LayoutElementTreeNode {
					layoutElement   = child_element,
					position        = child_position,
					nextChildOffset = {
						f32(child_element.config.layout.padding.left),
						f32(child_element.config.layout.padding.top),
					},
				}
				ctx.treeNodeVisited.internalArray[new_node_index] = false

				if !child_element.exiting {
					if layout_config.layoutDirection == .LeftToRight {
						current_element_tree_node.nextChildOffset.x +=
							child_element.dimensions.width + f32(layout_config.childGap)
					} else {
						current_element_tree_node.nextChildOffset.y +=
							child_element.dimensions.height + f32(layout_config.childGap)
					}
				}
			}
		}

		if root.clipElementId != 0 {
			clip_hash_map_item := _get_hash_map_item(root.clipElementId)
			if clip_hash_map_item != nil &&
			   !_element_is_offscreen(&clip_hash_map_item.boundingBox) {
				_add_render_command(
					RenderCommand {
						id = _hash_number(root_element.id, u32(root_element.children.length) + 11).id,
						commandType = .ScissorEnd,
					},
				)
			}
		}
	}
}
