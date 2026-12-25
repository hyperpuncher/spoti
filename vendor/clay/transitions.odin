package clay

@(private)
_clone_elements_with_exit_transition :: proc "contextless" () {
	ctx := GetCurrentContext()
	next_index := ctx.layoutElements.capacity - 1
	next_child_index := ctx.layoutElementChildren.capacity - 1

	for i in 0 ..< ctx.transitionDatas.length {
		data := _array_get(&ctx.transitionDatas, i)
		if data.transitionOut {
			bfs_buffer := ctx.openLayoutElementStack
			bfs_buffer.length = 0
			new_element := _array_set_dont_touch_length(
				&ctx.layoutElements,
				next_index,
				data.elementThisFrame^,
			)
			_array_set_dont_touch_length(
				&ctx.layoutElementIdStrings,
				next_index,
				_array_get_check_capacity(
					&ctx.layoutElementIdStrings,
					_element_index(ctx, data.elementThisFrame),
				)^,
			)
			_array_add(&bfs_buffer, next_index)
			data.elementThisFrame = new_element
			next_index -= 1

			buffer_index: i32 = 0
			for buffer_index < bfs_buffer.length {
				layout_element := _array_get_check_capacity(
					&ctx.layoutElements,
					_array_get_value(&bfs_buffer, buffer_index),
				)
				buffer_index += 1
				for j := i32(layout_element.children.length) - 1; j >= 0; j -= 1 {
					child_element := _array_get_check_capacity(
						&ctx.layoutElements,
						layout_element.children.elements[j],
					)
					_array_add(&bfs_buffer, next_index)
					_array_set_dont_touch_length(&ctx.layoutElements, next_index, child_element^)
					_array_set_dont_touch_length(
						&ctx.layoutElementIdStrings,
						next_index,
						_array_get_check_capacity(
							&ctx.layoutElementIdStrings,
							_element_index(ctx, child_element),
						)^,
					)
					_array_set_dont_touch_length(
						&ctx.layoutElementChildren,
						next_child_index,
						next_index,
					)
					next_index -= 1
					next_child_index -= 1
				}
				layout_element.children.elements = ctx.layoutElementChildren.internalArray[next_child_index +
				1:]
			}
		}
	}
}

@(private)
_apply_transitioned_properties_to_element :: proc "contextless" (
	current_element: ^_LayoutElement,
	properties: TransitionPropertyFlags,
	current_transition_data: TransitionData,
	bounding_box: ^BoundingBox,
	reparented: bool,
) {
	if .Width in properties {
		if !reparented {
			current_element.dimensions.width = current_transition_data.boundingBox.width
			current_element.config.layout.sizing.width = SizingFixed(
				current_transition_data.boundingBox.width,
			)
		} else {
			bounding_box.width = current_transition_data.boundingBox.width
		}
	}
	if .Height in properties {
		if !reparented {
			current_element.dimensions.height = current_transition_data.boundingBox.height
			current_element.config.layout.sizing.height = SizingFixed(
				current_transition_data.boundingBox.height,
			)
		} else {
			bounding_box.height = current_transition_data.boundingBox.height
		}
	}
	if .X in properties {
		bounding_box.x = current_transition_data.boundingBox.x
	}
	if .Y in properties {
		bounding_box.y = current_transition_data.boundingBox.y
	}
	if .OverlayColor in properties {
		current_element.config.overlayColor = current_transition_data.overlayColor
	}
	if .BackgroundColor in properties {
		current_element.config.backgroundColor = current_transition_data.backgroundColor
	}
	if .BorderColor in properties {
		current_element.config.border.color = current_transition_data.borderColor
	}
	if .BorderWidth in properties {
		current_element.config.border.width = current_transition_data.borderWidth
	}
}

@(private)
_lerp_f32 :: #force_inline proc "contextless" (from, to, mix: f32) -> f32 {
	return from + (to - from) * mix
}

EaseOut :: proc "c" (arguments: TransitionCallbackArguments) -> bool {
	ratio: f32 = 1
	if arguments.duration > 0 {
		ratio = min(arguments.elapsedTime / arguments.duration, 1)
	}
	inverse := 1.0 - ratio
	lerp_amount := 1.0 - (inverse * inverse * inverse)
	if .X in arguments.properties {
		arguments.current.boundingBox.x = _lerp_f32(
			arguments.initial.boundingBox.x,
			arguments.target.boundingBox.x,
			lerp_amount,
		)
	}
	if .Y in arguments.properties {
		arguments.current.boundingBox.y = _lerp_f32(
			arguments.initial.boundingBox.y,
			arguments.target.boundingBox.y,
			lerp_amount,
		)
	}
	if .Width in arguments.properties {
		arguments.current.boundingBox.width = _lerp_f32(
			arguments.initial.boundingBox.width,
			arguments.target.boundingBox.width,
			lerp_amount,
		)
	}
	if .Height in arguments.properties {
		arguments.current.boundingBox.height = _lerp_f32(
			arguments.initial.boundingBox.height,
			arguments.target.boundingBox.height,
			lerp_amount,
		)
	}
	if .BackgroundColor in arguments.properties {
		arguments.current.backgroundColor = Color {
			_lerp_f32(
				arguments.initial.backgroundColor.r,
				arguments.target.backgroundColor.r,
				lerp_amount,
			),
			_lerp_f32(
				arguments.initial.backgroundColor.g,
				arguments.target.backgroundColor.g,
				lerp_amount,
			),
			_lerp_f32(
				arguments.initial.backgroundColor.b,
				arguments.target.backgroundColor.b,
				lerp_amount,
			),
			_lerp_f32(
				arguments.initial.backgroundColor.a,
				arguments.target.backgroundColor.a,
				lerp_amount,
			),
		}
	}
	if .OverlayColor in arguments.properties {
		arguments.current.overlayColor = Color {
			_lerp_f32(
				arguments.initial.overlayColor.r,
				arguments.target.overlayColor.r,
				lerp_amount,
			),
			_lerp_f32(
				arguments.initial.overlayColor.g,
				arguments.target.overlayColor.g,
				lerp_amount,
			),
			_lerp_f32(
				arguments.initial.overlayColor.b,
				arguments.target.overlayColor.b,
				lerp_amount,
			),
			_lerp_f32(
				arguments.initial.overlayColor.a,
				arguments.target.overlayColor.a,
				lerp_amount,
			),
		}
	}
	if .BorderColor in arguments.properties {
		arguments.current.borderColor = Color {
			_lerp_f32(
				arguments.initial.borderColor.r,
				arguments.target.borderColor.r,
				lerp_amount,
			),
			_lerp_f32(
				arguments.initial.borderColor.g,
				arguments.target.borderColor.g,
				lerp_amount,
			),
			_lerp_f32(
				arguments.initial.borderColor.b,
				arguments.target.borderColor.b,
				lerp_amount,
			),
			_lerp_f32(
				arguments.initial.borderColor.a,
				arguments.target.borderColor.a,
				lerp_amount,
			),
		}
	}
	if .BorderWidth in arguments.properties {
		arguments.current.borderWidth = BorderWidth {
			left            = u16(
				_lerp_f32(
					f32(arguments.initial.borderWidth.left),
					f32(arguments.target.borderWidth.left),
					lerp_amount,
				),
			),
			right           = u16(
				_lerp_f32(
					f32(arguments.initial.borderWidth.right),
					f32(arguments.target.borderWidth.right),
					lerp_amount,
				),
			),
			top             = u16(
				_lerp_f32(
					f32(arguments.initial.borderWidth.top),
					f32(arguments.target.borderWidth.top),
					lerp_amount,
				),
			),
			bottom          = u16(
				_lerp_f32(
					f32(arguments.initial.borderWidth.bottom),
					f32(arguments.target.borderWidth.bottom),
					lerp_amount,
				),
			),
			betweenChildren = u16(
				_lerp_f32(
					f32(arguments.initial.borderWidth.betweenChildren),
					f32(arguments.target.borderWidth.betweenChildren),
					lerp_amount,
				),
			),
		}
	}
	return ratio >= 1
}
