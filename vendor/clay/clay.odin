package clay

import "base:intrinsics"
import "core:simd"

@(private)
_current_context: ^Context

@(private)
_default_max_element_count: i32 = 8192

@(private)
_default_max_measure_text_word_cache_count: i32 = 16384

@(private)
_measure_text: proc "c" (
	text: StringSlice,
	config: ^TextElementConfig,
	userData: rawptr,
) -> Dimensions

@(private)
_query_scroll_offset: proc "c" (elementId: u32, userData: rawptr) -> Vector2

SetMeasureTextFunction :: proc "contextless" (
	measureTextFunction: proc "c" (
		text: StringSlice,
		config: ^TextElementConfig,
		userData: rawptr,
	) -> Dimensions,
	userData: rawptr,
) {
	ctx := GetCurrentContext()
	_measure_text = measureTextFunction
	ctx.measureTextUserData = userData
}

SetQueryScrollOffsetFunction :: proc "contextless" (
	queryScrollOffsetFunction: proc "c" (elementId: u32, userData: rawptr) -> Vector2,
	userData: rawptr,
) {
	ctx := GetCurrentContext()
	_query_scroll_offset = queryScrollOffsetFunction
	ctx.queryScrollOffsetUserData = userData
}

SetLayoutDimensions :: proc "contextless" (dimensions: Dimensions) {
	ctx := GetCurrentContext()
	ctx.rootResizedLastFrame =
		!_float_equal(ctx.layoutDimensions.width, dimensions.width) ||
		!_float_equal(ctx.layoutDimensions.height, dimensions.height)
	ctx.layoutDimensions = dimensions
}

GetLayoutDimensions :: proc "contextless" () -> Dimensions {
	return GetCurrentContext().layoutDimensions
}

SetPointerState :: proc "contextless" (position: Vector2, pointerDown: bool) {
	ctx := GetCurrentContext()
	if ctx.booleanWarnings.maxElementsExceeded {
		return
	}
	ctx.pointerInfo.position = position
	ctx.pointerOverIds.length = 0
	dfs_buffer := ctx.layoutElementChildrenBuffer
	for root_index := ctx.layoutElementTreeRoots.length - 1; root_index >= 0; root_index -= 1 {
		dfs_buffer.length = 0
		root := _array_get(&ctx.layoutElementTreeRoots, root_index)
		_array_add(&dfs_buffer, root.layoutElementIndex)
		ctx.treeNodeVisited.internalArray[0] = false
		found := false
		skip_tree := false
		for dfs_buffer.length > 0 {
			if ctx.treeNodeVisited.internalArray[dfs_buffer.length - 1] {
				dfs_buffer.length -= 1
				continue
			}
			ctx.treeNodeVisited.internalArray[dfs_buffer.length - 1] = true
			current_element := _array_get(
				&ctx.layoutElements,
				_array_get_value(&dfs_buffer, dfs_buffer.length - 1),
			)

			map_item := _get_hash_map_item(current_element.id)
			clip_element_id := _array_get_value(
				&ctx.layoutElementClipElementIds,
				_element_index(ctx, current_element),
			)
			clip_item := _get_hash_map_item(u32(clip_element_id))

			if map_item != nil && map_item.generation > ctx.generation {
				if !current_element.isTextElement &&
				   current_element.config.transition.handler != nil {
					for i in 0 ..< ctx.transitionDatas.length {
						data := _array_get(&ctx.transitionDatas, i)
						if data.elementId == current_element.id {
							if current_element.config.transition.interactionHandling ==
							   .DisableInteractionsWhileTransitioningPosition {
								if data.state == .Exiting ||
								   data.state == .Entering ||
								   ((data.activeProperties & TransitionPropertyPosition) != {} &&
										   data.state == .Transitioning) {
									skip_tree = true
								}
							} else if current_element.config.transition.interactionHandling ==
							   .AllowInteractionsWhileTransitioningPosition {
								if data.state == .Exiting {
									skip_tree = true
								}
							}
						}
					}
				}

				if skip_tree {
					dfs_buffer.length -= 1
					continue
				}

				element_box := map_item.boundingBox
				element_box.x -= root.pointerOffset.x
				element_box.y -= root.pointerOffset.y
				if _point_is_inside_rect(position, element_box) &&
				   (clip_element_id == 0 ||
						   _point_is_inside_rect(position, clip_item.boundingBox) ||
						   ctx.externalScrollHandlingEnabled) {
					if !skip_tree {
						if map_item.onHoverFunction != nil {
							map_item.onHoverFunction(
								map_item.elementId,
								ctx.pointerInfo,
								map_item.hoverFunctionUserData,
							)
						}
						_element_id_array_add(&ctx.pointerOverIds, map_item.elementId)
					}
					found = true
				}

				for i := i32(current_element.children.length) - 1; i >= 0; i -= 1 {
					_array_add(&dfs_buffer, current_element.children.elements[i])
					ctx.treeNodeVisited.internalArray[dfs_buffer.length - 1] = false
				}
			} else {
				dfs_buffer.length -= 1
			}
		}

		root_element := _array_get(&ctx.layoutElements, root.layoutElementIndex)
		if found &&
		   root_element.config.floating.attachTo != .None &&
		   root_element.config.floating.pointerCaptureMode == .Capture {
			break
		}
	}

	if pointerDown {
		if ctx.pointerInfo.state == .PressedThisFrame {
			ctx.pointerInfo.state = .Pressed
		} else if ctx.pointerInfo.state != .Pressed {
			ctx.pointerInfo.state = .PressedThisFrame
		}
	} else {
		if ctx.pointerInfo.state == .ReleasedThisFrame {
			ctx.pointerInfo.state = .Released
		} else if ctx.pointerInfo.state != .Released {
			ctx.pointerInfo.state = .ReleasedThisFrame
		}
	}
}

GetPointerState :: proc "contextless" () -> PointerData {
	return GetCurrentContext().pointerInfo
}

GetPointerOverIds :: proc "contextless" () -> ElementIdArray {
	return GetCurrentContext().pointerOverIds
}

Initialize :: proc "contextless" (
	arena: Arena,
	layoutDimensions: Dimensions,
	errorHandler: ErrorHandler,
) -> ^Context {
	a := arena
	base_offset := 64 - (uintptr(a.memory) % 64)
	if base_offset == 64 {
		base_offset = 0
	}
	a.memory = a.memory[base_offset:]
	ctx := _context_allocate_arena(&a)
	if ctx == nil {
		return nil
	}
	old_ctx := GetCurrentContext()
	ctx^ = Context {
		maxElementCount              = old_ctx.maxElementCount if old_ctx != nil else _default_max_element_count,
		maxMeasureTextCacheWordCount = old_ctx.maxMeasureTextCacheWordCount if old_ctx != nil else _default_max_measure_text_word_cache_count,
		errorHandler                 = errorHandler if errorHandler.handler != nil else ErrorHandler{handler = _error_handler_default},
		layoutDimensions             = layoutDimensions,
		internalArena                = a,
	}
	SetCurrentContext(ctx)
	_initialize_persistent_memory(ctx)
	_initialize_ephemeral_memory(ctx)
	for i in 0 ..< ctx.layoutElementsHashMap.capacity {
		ctx.layoutElementsHashMap.internalArray[i] = -1
	}
	for i in 0 ..< ctx.measureTextHashMap.capacity {
		ctx.measureTextHashMap.internalArray[i] = 0
	}
	ctx.measureTextHashMapInternal.length = 1
	ctx.layoutDimensions = layoutDimensions
	return ctx
}

GetCurrentContext :: #force_inline proc "contextless" () -> ^Context {
	return _current_context
}

SetCurrentContext :: proc "contextless" (ctx: ^Context) {
	_current_context = ctx
}

GetScrollOffset :: proc "contextless" () -> Vector2 {
	ctx := GetCurrentContext()
	if ctx.booleanWarnings.maxElementsExceeded {
		return {}
	}
	open_layout_element := _get_open_layout_element()
	for i in 0 ..< ctx.scrollContainerDatas.length {
		mapping := _array_get(&ctx.scrollContainerDatas, i)
		if mapping.elementId == open_layout_element.id {
			return mapping.scrollPosition
		}
	}
	return {}
}

UpdateScrollContainers :: proc "contextless" (
	enableDragScrolling: bool,
	scrollDelta: Vector2,
	deltaTime: f32,
) {
	ctx := GetCurrentContext()
	is_pointer_active :=
		enableDragScrolling &&
		(ctx.pointerInfo.state == .Pressed || ctx.pointerInfo.state == .PressedThisFrame)
	highest_priority_element_index: i32 = -1
	highest_priority_scroll_data: ^_ScrollContainerDataInternal = nil

	for i: i32 = 0; i < ctx.scrollContainerDatas.length; i += 1 {
		scroll_data := _array_get(&ctx.scrollContainerDatas, i)
		if !scroll_data.openThisFrame {
			_array_remove_swapback(&ctx.scrollContainerDatas, i)
			continue
		}
		scroll_data.openThisFrame = false
		hash_map_item := _get_hash_map_item(scroll_data.elementId)
		if hash_map_item == nil {
			_array_remove_swapback(&ctx.scrollContainerDatas, i)
			continue
		}

		if !is_pointer_active && scroll_data.pointerScrollActive {
			x_diff := scroll_data.scrollPosition.x - scroll_data.scrollOrigin.x
			if x_diff < -10 || x_diff > 10 {
				scroll_data.scrollMomentum.x =
					(scroll_data.scrollPosition.x - scroll_data.scrollOrigin.x) /
					(scroll_data.momentumTime * 25)
			}
			y_diff := scroll_data.scrollPosition.y - scroll_data.scrollOrigin.y
			if y_diff < -10 || y_diff > 10 {
				scroll_data.scrollMomentum.y =
					(scroll_data.scrollPosition.y - scroll_data.scrollOrigin.y) /
					(scroll_data.momentumTime * 25)
			}
			scroll_data.pointerScrollActive = false
			scroll_data.pointerOrigin = {0, 0}
			scroll_data.scrollOrigin = {0, 0}
			scroll_data.momentumTime = 0
		}

		scroll_data.scrollPosition.x += scroll_data.scrollMomentum.x
		scroll_data.scrollMomentum.x *= 0.95
		scroll_occurred := scrollDelta.x != 0 || scrollDelta.y != 0
		if (scroll_data.scrollMomentum.x > -0.1 && scroll_data.scrollMomentum.x < 0.1) ||
		   scroll_occurred {
			scroll_data.scrollMomentum.x = 0
		}
		scroll_data.scrollPosition.x = clamp(
			scroll_data.scrollPosition.x,
			-max(scroll_data.contentSize.width - scroll_data.layoutElement.dimensions.width, 0),
			0,
		)

		scroll_data.scrollPosition.y += scroll_data.scrollMomentum.y
		scroll_data.scrollMomentum.y *= 0.95
		if (scroll_data.scrollMomentum.y > -0.1 && scroll_data.scrollMomentum.y < 0.1) ||
		   scroll_occurred {
			scroll_data.scrollMomentum.y = 0
		}
		scroll_data.scrollPosition.y = clamp(
			scroll_data.scrollPosition.y,
			-max(scroll_data.contentSize.height - scroll_data.layoutElement.dimensions.height, 0),
			0,
		)

		for j in 0 ..< ctx.pointerOverIds.length {
			if scroll_data.layoutElement.id == _element_id_array_get(&ctx.pointerOverIds, j).id {
				highest_priority_element_index = j
				highest_priority_scroll_data = scroll_data
			}
		}
	}

	if highest_priority_element_index > -1 && highest_priority_scroll_data != nil {
		scroll_element := highest_priority_scroll_data.layoutElement
		clip_config := &scroll_element.config.clip
		can_scroll_vertically :=
			clip_config.vertical &&
			highest_priority_scroll_data.contentSize.height > scroll_element.dimensions.height
		can_scroll_horizontally :=
			clip_config.horizontal &&
			highest_priority_scroll_data.contentSize.width > scroll_element.dimensions.width
		if can_scroll_vertically {
			highest_priority_scroll_data.scrollPosition.y += scrollDelta.y * 10
		}
		if can_scroll_horizontally {
			highest_priority_scroll_data.scrollPosition.x += scrollDelta.x * 10
		}
		if is_pointer_active {
			highest_priority_scroll_data.scrollMomentum = {}
			if !highest_priority_scroll_data.pointerScrollActive {
				highest_priority_scroll_data.pointerOrigin = ctx.pointerInfo.position
				highest_priority_scroll_data.scrollOrigin =
					highest_priority_scroll_data.scrollPosition
				highest_priority_scroll_data.pointerScrollActive = true
			} else {
				scroll_delta_x: f32 = 0
				scroll_delta_y: f32 = 0
				if can_scroll_horizontally {
					old_x := highest_priority_scroll_data.scrollPosition.x
					highest_priority_scroll_data.scrollPosition.x =
						highest_priority_scroll_data.scrollOrigin.x +
						(ctx.pointerInfo.position.x - highest_priority_scroll_data.pointerOrigin.x)
					highest_priority_scroll_data.scrollPosition.x = clamp(
						highest_priority_scroll_data.scrollPosition.x,
						-(highest_priority_scroll_data.contentSize.width -
							highest_priority_scroll_data.boundingBox.width),
						0,
					)
					scroll_delta_x = highest_priority_scroll_data.scrollPosition.x - old_x
				}
				if can_scroll_vertically {
					old_y := highest_priority_scroll_data.scrollPosition.y
					highest_priority_scroll_data.scrollPosition.y =
						highest_priority_scroll_data.scrollOrigin.y +
						(ctx.pointerInfo.position.y - highest_priority_scroll_data.pointerOrigin.y)
					highest_priority_scroll_data.scrollPosition.y = clamp(
						highest_priority_scroll_data.scrollPosition.y,
						-(highest_priority_scroll_data.contentSize.height -
							highest_priority_scroll_data.boundingBox.height),
						0,
					)
					scroll_delta_y = highest_priority_scroll_data.scrollPosition.y - old_y
				}
				if scroll_delta_x > -0.1 &&
				   scroll_delta_x < 0.1 &&
				   scroll_delta_y > -0.1 &&
				   scroll_delta_y < 0.1 &&
				   highest_priority_scroll_data.momentumTime > 0.15 {
					highest_priority_scroll_data.momentumTime = 0
					highest_priority_scroll_data.pointerOrigin = ctx.pointerInfo.position
					highest_priority_scroll_data.scrollOrigin =
						highest_priority_scroll_data.scrollPosition
				} else {
					highest_priority_scroll_data.momentumTime += deltaTime
				}
			}
		}
		if can_scroll_vertically {
			highest_priority_scroll_data.scrollPosition.y = clamp(
				highest_priority_scroll_data.scrollPosition.y,
				-(highest_priority_scroll_data.contentSize.height -
					scroll_element.dimensions.height),
				0,
			)
		}
		if can_scroll_horizontally {
			highest_priority_scroll_data.scrollPosition.x = clamp(
				highest_priority_scroll_data.scrollPosition.x,
				-(highest_priority_scroll_data.contentSize.width -
					scroll_element.dimensions.width),
				0,
			)
		}
	}
}

BeginLayout :: proc "contextless" () {
	ctx := GetCurrentContext()
	_initialize_ephemeral_memory(ctx)
	ctx.generation += 1
	root_dimensions := Dimensions{ctx.layoutDimensions.width, ctx.layoutDimensions.height}
	if ctx.debugModeEnabled {
		root_dimensions.width -= f32(_debug_view_width)
	}
	ctx.booleanWarnings = {}
	_OpenElementWithId(ID("Clay__RootContainer"))
	_ = ConfigureOpenElement(
		ElementDeclaration {
			layout = {
				sizing = {SizingFixed(root_dimensions.width), SizingFixed(root_dimensions.height)},
			},
		},
	)
	_array_add(&ctx.openLayoutElementStack, 0)
	_array_add(&ctx.layoutElementTreeRoots, _LayoutElementTreeRoot{layoutElementIndex = 0})
}

EndLayout :: proc "contextless" (deltaTime: f32 = 0) -> ClayArray(RenderCommand) {
	ctx := GetCurrentContext()
	_CloseElement()

	if ctx.openLayoutElementStack.length > 1 {
		_report_error(
			ctx,
			.UnbalancedOpenClose,
			"There were still open layout elements when EndLayout was called. This results from an unequal number of calls to Clay__OpenElement and Clay__CloseElement.",
		)
	}

	// Prune non exiting transitions
	for i: i32 = 0; i < ctx.transitionDatas.length; i += 1 {
		data := _array_get(&ctx.transitionDatas, i)
		hash_map_item := _get_hash_map_item(data.elementId)
		if !data.transitionOut &&
		   (hash_map_item.generation <= ctx.generation ||
				   hash_map_item.layoutElement.config.transition.handler == nil) {
			_array_remove_swapback(&ctx.transitionDatas, i)
			i -= 1
			continue
		}
	}

	element_ids_to_remove_transitions := ctx.reusableElementIndexBuffer
	element_ids_to_remove_transitions.length = 0

	for i: i32 = 0; i < ctx.transitionDatas.length; i += 1 {
		data := _array_get(&ctx.transitionDatas, i)
		hash_map_item := _get_hash_map_item(data.elementId)
		if data.transitionOut {
			config := &data.elementThisFrame.config.transition
			if hash_map_item.generation <= ctx.generation {
				parent_hash_map_item := _get_hash_map_item(data.parentId)
				if config.exit.trigger == .TriggerWhenParentExits ||
				   parent_hash_map_item == nil ||
				   parent_hash_map_item.generation > ctx.generation {
					if data.state != .Exiting {
						if parent_hash_map_item.generation <= ctx.generation {
							data.elementThisFrame.config.floating.attachTo = .Root
							data.elementThisFrame.config.floating.offset = {
								hash_map_item.boundingBox.x,
								hash_map_item.boundingBox.y,
							}
							data.elementThisFrame.config.floating.parentId =
								_HashString(MakeString("Clay__RootContainer"), 0).id
						}
						hash_map_item.appearedThisFrame = false
						data.elementThisFrame.exiting = true
						data.elementThisFrame.config.layout.sizing.width = SizingFixed(
							data.elementThisFrame.dimensions.width,
						)
						data.elementThisFrame.config.layout.sizing.height = SizingFixed(
							data.elementThisFrame.dimensions.height,
						)
						data.state = .Exiting
						data.activeProperties = config.properties
						data.elapsedTime = 0
						data.targetState = config.exit.setFinalState(
							data.targetState,
							config.properties,
						)
					}

					bfs_buffer := ctx.openLayoutElementStack
					bfs_buffer.length = 0
					data.elementThisFrame = _array_add(&ctx.layoutElements, data.elementThisFrame^)
					exiting_element_index := _element_index(ctx, data.elementThisFrame)
					_array_add(
						&ctx.layoutElementIdStrings,
						_array_get_check_capacity(
							&ctx.layoutElementIdStrings,
							exiting_element_index,
						)^,
					)
					_array_add(
						&ctx.layoutElementClipElementIds,
						_array_get_check_capacity(
							&ctx.layoutElementClipElementIds,
							exiting_element_index,
						)^,
					)
					_array_add(&bfs_buffer, exiting_element_index)
					buffer_index: i32 = 0
					for buffer_index < bfs_buffer.length {
						layout_element := _array_get_check_capacity(
							&ctx.layoutElements,
							_array_get_value(&bfs_buffer, buffer_index),
						)
						bfs_map_item := _get_hash_map_item(layout_element.id)
						if bfs_map_item.generation <= ctx.generation {
							_add_hash_map_item(ElementId{id = layout_element.id}, layout_element)
							first_child_slot := ctx.layoutElementChildren.length
							new_children_length := layout_element.children.length
							for j in 0 ..< i32(layout_element.children.length) {
								child_element := _array_get_check_capacity(
									&ctx.layoutElements,
									layout_element.children.elements[j],
								)
								child_map_item := _get_hash_map_item(child_element.id)
								if child_map_item.generation <= ctx.generation {
									if !child_element.isTextElement &&
									   child_element.config.transition.handler != nil {
										_array_add(
											&element_ids_to_remove_transitions,
											i32(child_element.id),
										)
									}
									child_element_index := _element_index(ctx, child_element)
									new_child_element := _array_add(
										&ctx.layoutElements,
										child_element^,
									)
									_array_add(
										&ctx.layoutElementIdStrings,
										_array_get_check_capacity(
											&ctx.layoutElementIdStrings,
											child_element_index,
										)^,
									)
									_array_add(
										&ctx.layoutElementClipElementIds,
										_array_get_check_capacity(
											&ctx.layoutElementClipElementIds,
											child_element_index,
										)^,
									)
									_array_add(&bfs_buffer, ctx.layoutElements.length - 1)
									if new_child_element.isTextElement {
										new_child_element.textElementData.wrappedLines.length = 0
									}
									_array_add(
										&ctx.layoutElementChildren,
										ctx.layoutElements.length - 1,
									)
								} else {
									new_children_length -= 1
								}
							}
							layout_element.children = _LayoutElementChildren {
								elements = ctx.layoutElementChildren.internalArray[first_child_slot:],
								length   = new_children_length,
							}
						}
						buffer_index += 1
					}
					hash_map_item.layoutElement = data.elementThisFrame

					floating_config := &hash_map_item.layoutElement.config.floating
					if parent_hash_map_item.generation > ctx.generation &&
					   floating_config.attachTo == .None {
						parent_element := parent_hash_map_item.layoutElement
						new_children_start_index := ctx.layoutElementChildren.length
						found := false
						if config.exit.siblingOrdering == .UnderneathSiblings {
							_array_add(&ctx.layoutElementChildren, exiting_element_index)
							found = true
						}
						for j in 0 ..< i32(parent_element.children.length) {
							if config.exit.siblingOrdering == .NaturalOrder &&
							   u32(j) == data.siblingIndex {
								_array_add(&ctx.layoutElementChildren, exiting_element_index)
								found = true
							}
							_array_add(
								&ctx.layoutElementChildren,
								parent_element.children.elements[j],
							)
						}
						if !found {
							_array_add(&ctx.layoutElementChildren, exiting_element_index)
						}
						parent_element.children.length += 1
						parent_element.children.elements = ctx.layoutElementChildren.internalArray[new_children_start_index:]
					} else {
						_array_add(
							&ctx.layoutElementTreeRoots,
							_LayoutElementTreeRoot {
								layoutElementIndex = _element_index(ctx, data.elementThisFrame),
								parentId = floating_config.parentId,
								zIndex = floating_config.zIndex,
							},
						)
					}
				} else {
					_array_remove_swapback(&ctx.transitionDatas, i)
					i -= 1
					continue
				}
			}
		}
	}

	for i in 0 ..< element_ids_to_remove_transitions.length {
		target_id := u32(_array_get_value(&element_ids_to_remove_transitions, i))
		for j in 0 ..< ctx.transitionDatas.length {
			if _array_get(&ctx.transitionDatas, j).elementId == target_id {
				_array_remove_swapback(&ctx.transitionDatas, j)
				break
			}
		}
	}

	if ctx.booleanWarnings.maxElementsExceeded {
		message := MakeString("Clay Error: Layout elements exceeded Clay__maxElementCount")
		_add_render_command(
			RenderCommand {
				boundingBox = {
					ctx.layoutDimensions.width / 2 - 59 * 4,
					ctx.layoutDimensions.height / 2,
					0,
					0,
				},
				renderData = {
					text = {
						stringContents = StringSlice {
							length = message.length,
							chars = message.chars,
							baseChars = message.chars,
						},
						textColor = {255, 0, 0, 255},
						fontSize = 16,
					},
				},
				commandType = .Text,
			},
		)
	} else {
		if ctx.transitionDatas.length > 0 {
			_calculate_final_layout(false, false)

			for i := i32(0); i < ctx.transitionDatas.length; i += 1 {
				transition_data := _array_get(&ctx.transitionDatas, i)
				current_element := transition_data.elementThisFrame
				map_item := _get_hash_map_item(transition_data.elementId)
				parent_map_item := _get_hash_map_item(transition_data.parentId)
				target_state := transition_data.targetState
				if transition_data.state != .Exiting {
					target_state = TransitionData {
						boundingBox     = map_item.boundingBox,
						backgroundColor = current_element.config.backgroundColor,
						overlayColor    = current_element.config.overlayColor,
						borderColor     = current_element.config.border.color,
						borderWidth     = current_element.config.border.width,
					}
				}
				old_target_state := transition_data.targetState
				transition_data.targetState = target_state
				if map_item.appearedThisFrame {
					if current_element.config.transition.enter.setInitialState != nil &&
					   !(parent_map_item.appearedThisFrame &&
							   current_element.config.transition.enter.trigger ==
								   .SkipOnFirstParentFrame) {
						transition_data.state = .Entering
						transition_data.initialState =
							current_element.config.transition.enter.setInitialState(
								transition_data.targetState,
								current_element.config.transition.properties,
							)
						transition_data.currentState = transition_data.initialState
						transition_data.activeProperties =
							current_element.config.transition.properties
						_apply_transitioned_properties_to_element(
							current_element,
							current_element.config.transition.properties,
							transition_data.initialState,
							&map_item.boundingBox,
							transition_data.reparented,
						)
					} else {
						transition_data.initialState = target_state
						transition_data.currentState = target_state
						transition_data.activeProperties = {}
					}
				} else {
					if transition_data.state != .Exiting {
						parent_scroll_offset :=
							parent_map_item.layoutElement.config.clip.childOffset
						new_relative_position := Vector2 {
							map_item.boundingBox.x -
							parent_map_item.boundingBox.x -
							parent_scroll_offset.x,
							map_item.boundingBox.y -
							parent_map_item.boundingBox.y -
							parent_scroll_offset.y,
						}
						old_relative_position := transition_data.oldParentRelativePosition
						transition_data.oldParentRelativePosition = new_relative_position
						properties := current_element.config.transition.properties
						new_active_properties: TransitionPropertyFlags = {}
						if .X in properties {
							if !_float_equal(
								   old_target_state.boundingBox.x,
								   target_state.boundingBox.x,
							   ) &&
							   (!_float_equal(old_relative_position.x, new_relative_position.x) ||
									   transition_data.reparented) &&
							   !ctx.rootResizedLastFrame {
								new_active_properties += {.X}
							}
						}
						if .Y in properties {
							if !_float_equal(
								   old_target_state.boundingBox.y,
								   target_state.boundingBox.y,
							   ) &&
							   (!_float_equal(old_relative_position.y, new_relative_position.y) ||
									   transition_data.reparented) &&
							   !ctx.rootResizedLastFrame {
								new_active_properties += {.Y}
							}
						}
						if .Width in properties {
							if !_float_equal(
								   old_target_state.boundingBox.width,
								   target_state.boundingBox.width,
							   ) &&
							   !ctx.rootResizedLastFrame {
								new_active_properties += {.Width}
							}
						}
						if .Height in properties {
							if !_float_equal(
								   old_target_state.boundingBox.height,
								   target_state.boundingBox.height,
							   ) &&
							   !ctx.rootResizedLastFrame {
								new_active_properties += {.Height}
							}
						}
						if .BackgroundColor in properties &&
						   old_target_state.backgroundColor != target_state.backgroundColor {
							new_active_properties += {.BackgroundColor}
						}
						if .OverlayColor in properties &&
						   old_target_state.overlayColor != target_state.overlayColor {
							new_active_properties += {.OverlayColor}
						}
						if .BorderColor in properties &&
						   old_target_state.borderColor != target_state.borderColor {
							new_active_properties += {.BorderColor}
						}
						if .BorderWidth in properties &&
						   old_target_state.borderWidth != target_state.borderWidth {
							new_active_properties += {.BorderWidth}
						}

						if new_active_properties != {} {
							transition_data.elapsedTime = 0
							transition_data.initialState = transition_data.currentState
							transition_data.state = .Transitioning
							transition_data.activeProperties += new_active_properties
						}
					}

					if transition_data.state == .Idle {
						transition_data.initialState = target_state
						transition_data.currentState = target_state
						transition_data.targetState = target_state
						transition_data.activeProperties = {}
					} else {
						transition_complete := current_element.config.transition.handler(
							TransitionCallbackArguments {
								transitionState = transition_data.state,
								initial = transition_data.initialState,
								current = &transition_data.currentState,
								target = target_state,
								elapsedTime = transition_data.elapsedTime,
								duration = current_element.config.transition.duration,
								properties = transition_data.activeProperties,
							},
						)
						_apply_transitioned_properties_to_element(
							current_element,
							transition_data.activeProperties,
							transition_data.currentState,
							&map_item.boundingBox,
							transition_data.reparented,
						)
						transition_data.elapsedTime += deltaTime

						if transition_complete {
							if transition_data.state == .Entering ||
							   transition_data.state == .Transitioning {
								transition_data.state = .Idle
								transition_data.elapsedTime = 0
								transition_data.reparented = false
								transition_data.activeProperties = {}
							} else if transition_data.state == .Exiting {
								_array_remove_swapback(&ctx.transitionDatas, i)
							}
						}
					}
				}
			}

			if ctx.debugModeEnabled {
				ctx.warningsEnabled = false
				_render_debug_view()
				ctx.warningsEnabled = true
			}

			if ctx.booleanWarnings.maxElementsExceeded {
				message := MakeString(
					"Clay Error: Debug view caused layout element count to exceed Clay__maxElementCount",
				)
				_add_render_command(
					RenderCommand {
						boundingBox = {
							ctx.layoutDimensions.width / 2 - 59 * 4,
							ctx.layoutDimensions.height / 2,
							0,
							0,
						},
						renderData = {
							text = {
								stringContents = StringSlice {
									length = message.length,
									chars = message.chars,
									baseChars = message.chars,
								},
								textColor = {255, 0, 0, 255},
								fontSize = 16,
							},
						},
						commandType = .Text,
					},
				)
			} else {
				_calculate_final_layout(true, true)
				_clone_elements_with_exit_transition()
			}
		} else {
			if ctx.debugModeEnabled {
				ctx.warningsEnabled = false
				_render_debug_view()
				ctx.warningsEnabled = true
			}

			if ctx.booleanWarnings.maxElementsExceeded {
				message := MakeString(
					"Clay Error: Debug view caused layout element count to exceed Clay__maxElementCount",
				)
				_add_render_command(
					RenderCommand {
						boundingBox = {
							ctx.layoutDimensions.width / 2 - 59 * 4,
							ctx.layoutDimensions.height / 2,
							0,
							0,
						},
						renderData = {
							text = {
								stringContents = StringSlice {
									length = message.length,
									chars = message.chars,
									baseChars = message.chars,
								},
								textColor = {255, 0, 0, 255},
								fontSize = 16,
							},
						},
						commandType = .Text,
					},
				)
			} else {
				_calculate_final_layout(false, true)
			}
		}
	}

	// Prune stale hash map items (skip empty 64-byte chunks with SIMD)
	when #defined(simd.NATIVE_SIMD_BIT_WIDTH) {
		CHUNK_LANES :: max(4, simd.NATIVE_SIMD_BIT_WIDTH / 32)
	} else {
		CHUNK_LANES :: 4
	}
	EMPTY_CHUNK :: (#simd[CHUNK_LANES]i32)(-1)
	buckets := ctx.layoutElementsHashMap.internalArray
	cap := ctx.layoutElementsHashMap.capacity
	for base: i32 = 0; base < cap; {
		if base + CHUNK_LANES <= cap {
			chunk := intrinsics.unaligned_load(cast(^#simd[CHUNK_LANES]i32)&buckets[base])
			if simd.reduce_and(simd.lanes_eq(chunk, EMPTY_CHUNK)) == max(u32) {
				base += CHUNK_LANES
				continue
			}
		}
		chunk_end := min(base + CHUNK_LANES, cap)
		for i in base ..< chunk_end {
			current_element_index := buckets[i]
			if current_element_index == -1 {
				continue
			}
			previous_element_index: i32 = -1
			for current_element_index != -1 {
				current_item := _array_get(
					&ctx.layoutElementsHashMapInternal,
					current_element_index,
				)
				next_index := current_item.nextIndex
				if current_item.generation <= ctx.generation {
					_array_set(
						&ctx.layoutElementsHashMapInternal,
						current_element_index,
						_LayoutElementHashMapItem{nextIndex = -1},
					)
					_array_add(&ctx.layoutElementsHashMapFreeList, current_element_index)
					if previous_element_index == -1 {
						_array_set(&ctx.layoutElementsHashMap, i, next_index)
						current_element_index = next_index
						previous_element_index = -1
					} else {
						previous_item := _array_get(
							&ctx.layoutElementsHashMapInternal,
							previous_element_index,
						)
						previous_item.nextIndex = next_index
						current_element_index = next_index
					}
				} else {
					previous_element_index = current_element_index
					current_element_index = next_index
				}
			}
		}
		base = chunk_end
	}

	return ctx.renderCommands
}

GetOpenElementId :: #force_inline proc "contextless" () -> u32 {
	return _get_open_layout_element().id
}

GetElementId :: #force_inline proc "contextless" (id: String) -> ElementId {
	return _HashString(id, 0)
}

GetElementIdWithIndex :: #force_inline proc "contextless" (id: String, index: u32) -> ElementId {
	return _HashStringWithOffset(id, index, 0)
}

Hovered :: proc "contextless" () -> bool {
	ctx := GetCurrentContext()
	if ctx.booleanWarnings.maxElementsExceeded {
		return false
	}
	open_layout_element := _get_open_layout_element()
	for i in 0 ..< ctx.pointerOverIds.length {
		if _element_id_array_get(&ctx.pointerOverIds, i).id == open_layout_element.id {
			return true
		}
	}
	return false
}

OnHover :: proc "contextless" (
	onHoverFunction: proc "c" (id: ElementId, pointerData: PointerData, userData: rawptr),
	userData: rawptr,
) {
	ctx := GetCurrentContext()
	if ctx.booleanWarnings.maxElementsExceeded {
		return
	}
	open_layout_element := _get_open_layout_element()
	hash_map_item := _get_hash_map_item(open_layout_element.id)
	hash_map_item.onHoverFunction = onHoverFunction
	hash_map_item.hoverFunctionUserData = userData
}

PointerOver :: proc "contextless" (id: ElementId) -> bool {
	ctx := GetCurrentContext()
	for i in 0 ..< ctx.pointerOverIds.length {
		if _element_id_array_get(&ctx.pointerOverIds, i).id == id.id {
			return true
		}
	}
	return false
}

GetScrollContainerData :: proc "contextless" (id: ElementId) -> ScrollContainerData {
	ctx := GetCurrentContext()
	for i in 0 ..< ctx.scrollContainerDatas.length {
		scroll_data := _array_get(&ctx.scrollContainerDatas, i)
		if scroll_data.elementId == id.id {
			if scroll_data.layoutElement == nil {
				return {}
			}
			return ScrollContainerData {
				scrollPosition = &scroll_data.scrollPosition,
				scrollContainerDimensions = {
					scroll_data.boundingBox.width,
					scroll_data.boundingBox.height,
				},
				contentDimensions = scroll_data.contentSize,
				config = scroll_data.layoutElement.config.clip,
				found = true,
			}
		}
	}
	return {}
}

GetElementData :: proc "contextless" (id: ElementId) -> ElementData {
	item := _get_hash_map_item(id.id)
	if item == &_layout_element_hash_map_item_default {
		return {}
	}
	return ElementData{boundingBox = item.boundingBox, found = true}
}

RenderCommandArray_Get :: #force_inline proc "contextless" (
	array: ^ClayArray(RenderCommand),
	index: i32,
) -> ^RenderCommand {
	return _array_get(array, index)
}

SetCullingEnabled :: proc "contextless" (enabled: bool) {
	GetCurrentContext().disableCulling = !enabled
}

SetExternalScrollHandlingEnabled :: proc "contextless" (enabled: bool) {
	GetCurrentContext().externalScrollHandlingEnabled = enabled
}

GetMaxElementCount :: proc "contextless" () -> i32 {
	return GetCurrentContext().maxElementCount
}

SetMaxElementCount :: proc "contextless" (maxElementCount: i32) {
	ctx := GetCurrentContext()
	if ctx != nil {
		ctx.maxElementCount = maxElementCount
	} else {
		_default_max_element_count = maxElementCount
		_default_max_measure_text_word_cache_count = maxElementCount * 2
	}
}
