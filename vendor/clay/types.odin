package clay

String :: struct {
	isStaticallyAllocated: bool,
	length:                i32,
	chars:                 [^]u8,
}

StringSlice :: struct {
	length:    i32,
	chars:     [^]u8,
	baseChars: [^]u8,
}

Vector2 :: [2]f32

Dimensions :: struct {
	width:  f32,
	height: f32,
}

Arena :: struct {
	nextAllocation: uintptr,
	capacity:       uint,
	memory:         [^]u8,
}

BoundingBox :: struct {
	x:      f32,
	y:      f32,
	width:  f32,
	height: f32,
}

Color :: [4]f32

CornerRadius :: struct {
	topLeft:     f32,
	topRight:    f32,
	bottomLeft:  f32,
	bottomRight: f32,
}

ElementId :: struct {
	id:       u32,
	offset:   u32,
	baseId:   u32,
	stringId: String,
}

ElementIdArray :: struct {
	capacity:      i32,
	length:        i32,
	internalArray: [^]ElementId,
}

when ODIN_OS == .Windows {
	EnumBackingType :: u32
} else {
	EnumBackingType :: u8
}

RenderCommandType :: enum EnumBackingType {
	None,
	Rectangle,
	Border,
	Text,
	Image,
	ScissorStart,
	ScissorEnd,
	OverlayColorStart,
	OverlayColorEnd,
	Custom,
}

RectangleElementConfig :: struct {
	color: Color,
}

TextWrapMode :: enum EnumBackingType {
	Words,
	Newlines,
	None,
}

TextAlignment :: enum EnumBackingType {
	Left,
	Center,
	Right,
}

TextElementConfig :: struct {
	userData:      rawptr,
	textColor:     Color,
	fontId:        u16,
	fontSize:      u16,
	letterSpacing: u16,
	lineHeight:    u16,
	wrapMode:      TextWrapMode,
	textAlignment: TextAlignment,
}

AspectRatioElementConfig :: struct {
	aspectRatio: f32,
}

ImageElementConfig :: struct {
	imageData: rawptr,
}

CustomElementConfig :: struct {
	customData: rawptr,
}

BorderWidth :: struct {
	left:            u16,
	right:           u16,
	top:             u16,
	bottom:          u16,
	betweenChildren: u16,
}

BorderElementConfig :: struct {
	color: Color,
	width: BorderWidth,
}

TransitionData :: struct {
	boundingBox:     BoundingBox,
	backgroundColor: Color,
	overlayColor:    Color,
	borderColor:     Color,
	borderWidth:     BorderWidth,
}

TransitionState :: enum i32 {
	Idle,
	Entering,
	Transitioning,
	Exiting,
}

TransitionProperty :: enum i32 {
	X,
	Y,
	Width,
	Height,
	BackgroundColor,
	OverlayColor,
	CornerRadius,
	BorderColor,
	BorderWidth,
}

TransitionPropertyFlags :: bit_set[TransitionProperty;i32]
TransitionPropertyPosition :: TransitionPropertyFlags{.X, .Y}
TransitionPropertyDimensions :: TransitionPropertyFlags{.Width, .Height}
TransitionPropertyBoundingBox :: TransitionPropertyPosition + TransitionPropertyDimensions
TransitionPropertyBorder :: TransitionPropertyFlags{.BorderColor, .BorderWidth}

TransitionCallbackArguments :: struct {
	transitionState: TransitionState,
	initial:         TransitionData,
	current:         ^TransitionData,
	target:          TransitionData,
	elapsedTime:     f32,
	duration:        f32,
	properties:      TransitionPropertyFlags,
}

TransitionEnterTriggerType :: enum EnumBackingType {
	SkipOnFirstParentFrame,
	TriggerOnFirstParentFrame,
}

TransitionExitTriggerType :: enum EnumBackingType {
	SkipWhenParentExits,
	TriggerWhenParentExits,
}

TransitionInteractionHandlingType :: enum EnumBackingType {
	DisableInteractionsWhileTransitioningPosition,
	AllowInteractionsWhileTransitioningPosition,
}

ExitTransitionSiblingOrdering :: enum EnumBackingType {
	UnderneathSiblings,
	NaturalOrder,
	AboveSiblings,
}

TransitionElementConfig :: struct {
	handler:             proc "c" (args: TransitionCallbackArguments) -> bool,
	duration:            f32,
	properties:          TransitionPropertyFlags,
	interactionHandling: TransitionInteractionHandlingType,
	enter:               struct {
		setInitialState: proc "c" (
			initialState: TransitionData,
			properties: TransitionPropertyFlags,
		) -> TransitionData,
		trigger:         TransitionEnterTriggerType,
	},
	exit:                struct {
		setFinalState:   proc "c" (
			finalState: TransitionData,
			properties: TransitionPropertyFlags,
		) -> TransitionData,
		trigger:         TransitionExitTriggerType,
		siblingOrdering: ExitTransitionSiblingOrdering,
	},
}

ClipElementConfig :: struct {
	horizontal:  bool, // clip overflowing elements on the "X" axis
	vertical:    bool, // clip overflowing elements on the "Y" axis
	childOffset: Vector2, // offsets the [X,Y] positions of all child elements, primarily for scrolling containers
}

FloatingAttachPointType :: enum EnumBackingType {
	LeftTop,
	LeftCenter,
	LeftBottom,
	CenterTop,
	CenterCenter,
	CenterBottom,
	RightTop,
	RightCenter,
	RightBottom,
}

FloatingAttachPoints :: struct {
	element: FloatingAttachPointType,
	parent:  FloatingAttachPointType,
}

PointerCaptureMode :: enum EnumBackingType {
	Capture,
	Passthrough,
}

FloatingAttachToElement :: enum EnumBackingType {
	None,
	Parent,
	ElementWithId,
	Root,
}

FloatingClipToElement :: enum EnumBackingType {
	None,
	AttachedParent,
}

FloatingElementConfig :: struct {
	offset:             Vector2,
	expand:             Dimensions,
	parentId:           u32,
	zIndex:             i16,
	attachment:         FloatingAttachPoints,
	pointerCaptureMode: PointerCaptureMode,
	attachTo:           FloatingAttachToElement,
	clipTo:             FloatingClipToElement,
}

TextRenderData :: struct {
	stringContents: StringSlice,
	textColor:      Color,
	fontId:         u16,
	fontSize:       u16,
	letterSpacing:  u16,
	lineHeight:     u16,
}

RectangleRenderData :: struct {
	backgroundColor: Color,
	cornerRadius:    CornerRadius,
}

ImageRenderData :: struct {
	backgroundColor: Color,
	cornerRadius:    CornerRadius,
	imageData:       rawptr,
}

CustomRenderData :: struct {
	backgroundColor: Color,
	cornerRadius:    CornerRadius,
	customData:      rawptr,
}

ClipRenderData :: struct {
	horizontal: bool,
	vertical:   bool,
}

OverlayColorRenderData :: struct {
	color: Color,
}

BorderRenderData :: struct {
	color:        Color,
	cornerRadius: CornerRadius,
	width:        BorderWidth,
}

RenderCommandData :: struct #raw_union {
	rectangle:    RectangleRenderData,
	text:         TextRenderData,
	image:        ImageRenderData,
	custom:       CustomRenderData,
	border:       BorderRenderData,
	clip:         ClipRenderData,
	overlayColor: OverlayColorRenderData,
}

RenderCommand :: struct {
	boundingBox: BoundingBox,
	renderData:  RenderCommandData,
	userData:    rawptr,
	id:          u32,
	zIndex:      i16,
	commandType: RenderCommandType,
}

ScrollContainerData :: struct {
	scrollPosition:            ^Vector2,
	scrollContainerDimensions: Dimensions,
	contentDimensions:         Dimensions,
	config:                    ClipElementConfig,
	found:                     bool,
}

ElementData :: struct {
	boundingBox: BoundingBox,
	found:       bool,
}

PointerDataInteractionState :: enum EnumBackingType {
	PressedThisFrame,
	Pressed,
	ReleasedThisFrame,
	Released,
}

PointerData :: struct {
	position: Vector2,
	state:    PointerDataInteractionState,
}

SizingType :: enum EnumBackingType {
	Fit,
	Grow,
	Percent,
	Fixed,
}

SizingConstraintsMinMax :: struct {
	min: f32,
	max: f32,
}

SizingConstraints :: struct #raw_union {
	sizeMinMax:  SizingConstraintsMinMax,
	sizePercent: f32,
}

SizingAxis :: struct {
	constraints: SizingConstraints,
	type:        SizingType,
}

Sizing :: struct {
	width:  SizingAxis,
	height: SizingAxis,
}

Padding :: struct {
	left:   u16,
	right:  u16,
	top:    u16,
	bottom: u16,
}

LayoutDirection :: enum EnumBackingType {
	LeftToRight,
	TopToBottom,
}

LayoutAlignmentX :: enum EnumBackingType {
	Left,
	Right,
	Center,
}

LayoutAlignmentY :: enum EnumBackingType {
	Top,
	Bottom,
	Center,
}

ChildAlignment :: struct {
	x: LayoutAlignmentX,
	y: LayoutAlignmentY,
}

LayoutConfig :: struct {
	sizing:          Sizing,
	padding:         Padding,
	childGap:        u16,
	childAlignment:  ChildAlignment,
	layoutDirection: LayoutDirection,
}

ClayArray :: struct($type: typeid) {
	capacity:      i32,
	length:        i32,
	internalArray: [^]type,
}

ElementDeclaration :: struct {
	layout:          LayoutConfig,
	backgroundColor: Color,
	overlayColor:    Color,
	cornerRadius:    CornerRadius,
	aspectRatio:     AspectRatioElementConfig,
	image:           ImageElementConfig,
	floating:        FloatingElementConfig,
	custom:          CustomElementConfig,
	clip:            ClipElementConfig,
	border:          BorderElementConfig,
	transition:      TransitionElementConfig,
	userData:        rawptr,
}

ErrorType :: enum EnumBackingType {
	TextMeasurementFunctionNotProvided,
	ArenaCapacityExceeded,
	ElementsCapacityExceeded,
	TextMeasurementCapacityExceeded,
	DuplicateId,
	FloatingContainerParentNotFound,
	PercentageOver1,
	InternalError,
	UnbalancedOpenClose,
	HashMapCapacityExceeded,
}

ErrorData :: struct {
	errorType: ErrorType,
	errorText: String,
	userData:  rawptr,
}

ErrorHandler :: struct {
	handler:  proc "c" (errorData: ErrorData),
	userData: rawptr,
}

// Internal types

@(private)
_MAXFLOAT :: f32(3.40282346638528859812e+38)

@(private)
_EPSILON :: f32(0.01)

@(private)
_BooleanWarnings :: struct {
	maxElementsExceeded:           bool,
	maxRenderCommandsExceeded:     bool,
	maxTextMeasureCacheExceeded:   bool,
	textMeasurementFunctionNotSet: bool,
	hashMapCapacityExceeded:       bool,
}

@(private)
_Warning :: struct {
	baseMessage:    String,
	dynamicMessage: String,
}

@(private)
_WrappedTextLine :: struct {
	dimensions: Dimensions,
	line:       String,
}

@(private)
_WrappedTextLineSlice :: struct {
	length:        i32,
	internalArray: [^]_WrappedTextLine,
}

@(private)
_TextElementData :: struct {
	text:                String,
	preferredDimensions: Dimensions,
	wrappedLines:        _WrappedTextLineSlice,
}

@(private)
_LayoutElementChildren :: struct {
	elements: [^]i32,
	length:   u16,
}

@(private)
_LayoutElement :: struct {
	children:              _LayoutElementChildren,
	dimensions:            Dimensions,
	minDimensions:         Dimensions,
	using _:               struct #raw_union {
		config:  ElementDeclaration,
		using _: struct {
			textConfig:      TextElementConfig,
			textElementData: _TextElementData,
		},
	},
	id:                    u32,
	floatingChildrenCount: u16,
	isTextElement:         bool,
	exiting:               bool,
}

@(private)
_ScrollContainerDataInternal :: struct {
	layoutElement:       ^_LayoutElement,
	boundingBox:         BoundingBox,
	contentSize:         Dimensions,
	scrollOrigin:        Vector2,
	pointerOrigin:       Vector2,
	scrollMomentum:      Vector2,
	scrollPosition:      Vector2,
	previousDelta:       Vector2,
	momentumTime:        f32,
	elementId:           u32,
	openThisFrame:       bool,
	pointerScrollActive: bool,
}

@(private)
_TransitionDataInternal :: struct {
	initialState:              TransitionData,
	currentState:              TransitionData,
	targetState:               TransitionData,
	elementThisFrame:          ^_LayoutElement,
	oldParentRelativePosition: Vector2,
	elementId:                 u32,
	parentId:                  u32,
	siblingIndex:              u32,
	elapsedTime:               f32,
	state:                     TransitionState,
	transitionOut:             bool,
	reparented:                bool,
	activeProperties:          TransitionPropertyFlags,
}

@(private)
_LayoutElementHashMapItem :: struct {
	boundingBox:           BoundingBox,
	elementId:             ElementId,
	layoutElement:         ^_LayoutElement,
	onHoverFunction:       proc "c" (
		elementId: ElementId,
		pointerInfo: PointerData,
		userData: rawptr,
	),
	hoverFunctionUserData: rawptr,
	nextIndex:             i32,
	generation:            u32,
	appearedThisFrame:     bool,
	debugData:             struct {
		collision: bool,
		collapsed: bool,
	},
}

@(private)
_MeasuredWord :: struct {
	startOffset: i32,
	length:      i32,
	width:       f32,
	next:        i32,
}

@(private)
_MeasureTextCacheItem :: struct {
	unwrappedDimensions:     Dimensions,
	measuredWordsStartIndex: i32,
	minWidth:                f32,
	containsNewlines:        bool,
	id:                      u32,
	nextIndex:               i32,
	generation:              u32,
}

@(private)
_LayoutElementTreeNode :: struct {
	layoutElement:         ^_LayoutElement,
	position:              Vector2,
	nextChildOffset:       Vector2,
	parentMovedThisFramed: bool,
}

@(private)
_LayoutElementTreeRoot :: struct {
	layoutElementIndex: i32,
	parentId:           u32,
	clipElementId:      u32,
	zIndex:             i16,
	pointerOffset:      Vector2,
}

Context :: struct {
	maxElementCount:                    i32,
	maxMeasureTextCacheWordCount:       i32,
	warningsEnabled:                    bool,
	rootResizedLastFrame:               bool,
	errorHandler:                       ErrorHandler,
	booleanWarnings:                    _BooleanWarnings,
	warnings:                           ClayArray(_Warning),
	pointerInfo:                        PointerData,
	layoutDimensions:                   Dimensions,
	debugModeEnabled:                   bool,
	disableCulling:                     bool,
	externalScrollHandlingEnabled:      bool,
	debugSelectedElementId:             u32,
	generation:                         u32,
	arenaResetOffset:                   uintptr,
	measureTextUserData:                rawptr,
	queryScrollOffsetUserData:          rawptr,
	internalArena:                      Arena,
	layoutElements:                     ClayArray(_LayoutElement),
	renderCommands:                     ClayArray(RenderCommand),
	openLayoutElementStack:             ClayArray(i32),
	layoutElementChildren:              ClayArray(i32),
	layoutElementChildrenBuffer:        ClayArray(i32),
	reusableElementIndexBuffer:         ClayArray(i32),
	layoutElementClipElementIds:        ClayArray(i32),
	layoutElementIdStrings:             ClayArray(String),
	wrappedTextLines:                   ClayArray(_WrappedTextLine),
	layoutElementTreeNodeArray1:        ClayArray(_LayoutElementTreeNode),
	layoutElementTreeRoots:             ClayArray(_LayoutElementTreeRoot),
	layoutElementsHashMapInternal:      ClayArray(_LayoutElementHashMapItem),
	layoutElementsHashMap:              ClayArray(i32),
	layoutElementsHashMapFreeList:      ClayArray(i32),
	measureTextHashMapInternal:         ClayArray(_MeasureTextCacheItem),
	measureTextHashMapInternalFreeList: ClayArray(i32),
	measureTextHashMap:                 ClayArray(i32),
	measuredWords:                      ClayArray(_MeasuredWord),
	measuredWordsFreeList:              ClayArray(i32),
	openClipElementStack:               ClayArray(i32),
	pointerOverIds:                     ElementIdArray,
	scrollContainerDatas:               ClayArray(_ScrollContainerDataInternal),
	transitionDatas:                    ClayArray(_TransitionDataInternal),
	treeNodeVisited:                    ClayArray(bool),
	dynamicStringData:                  ClayArray(u8),
}

// Public convenience helpers matching upstream clay.odin

ConfigureOpenElement :: #force_inline proc "contextless" (config: ElementDeclaration) -> bool {
	_configure_open_element(config)
	return true
}

@(deferred_none = _CloseElement)
UI_WithId :: #force_inline proc "contextless" (
	id: ElementId,
) -> (
	proc "contextless" (config: ElementDeclaration) -> bool,
) {
	_OpenElementWithId(id)
	return ConfigureOpenElement
}

@(deferred_none = _CloseElement)
UI_AutoId :: #force_inline proc "contextless" (
) -> (
	proc "contextless" (config: ElementDeclaration) -> bool,
) {
	_OpenElement()
	return ConfigureOpenElement
}

UI :: proc {
	UI_WithId,
	UI_AutoId,
}

Text :: proc {
	TextStatic,
	TextDynamic,
}

TextStatic :: #force_inline proc "contextless" ($text: string, config: TextElementConfig) {
	wrapped := MakeString(text)
	wrapped.isStaticallyAllocated = true
	_OpenTextElement(wrapped, config)
}

TextDynamic :: #force_inline proc "contextless" (text: string, config: TextElementConfig) {
	_OpenTextElement(MakeString(text), config)
}

PaddingAll :: #force_inline proc "contextless" (allPadding: u16) -> Padding {
	return {left = allPadding, right = allPadding, top = allPadding, bottom = allPadding}
}

BorderOutside :: #force_inline proc "contextless" (width: u16) -> BorderWidth {
	return {width, width, width, width, 0}
}

BorderAll :: #force_inline proc "contextless" (width: u16) -> BorderWidth {
	return {width, width, width, width, width}
}

CornerRadiusAll :: #force_inline proc "contextless" (radius: f32) -> CornerRadius {
	return CornerRadius{radius, radius, radius, radius}
}

SizingFit :: #force_inline proc "contextless" (
	sizeMinMax: SizingConstraintsMinMax = {},
) -> SizingAxis {
	return SizingAxis{type = SizingType.Fit, constraints = {sizeMinMax = sizeMinMax}}
}

SizingGrow :: #force_inline proc "contextless" (
	sizeMinMax: SizingConstraintsMinMax = {},
) -> SizingAxis {
	return SizingAxis{type = SizingType.Grow, constraints = {sizeMinMax = sizeMinMax}}
}

SizingFixed :: #force_inline proc "contextless" (size: f32) -> SizingAxis {
	return SizingAxis{type = SizingType.Fixed, constraints = {sizeMinMax = {size, size}}}
}

SizingPercent :: #force_inline proc "contextless" (sizePercent: f32) -> SizingAxis {
	return SizingAxis{type = SizingType.Percent, constraints = {sizePercent = sizePercent}}
}

MakeString :: #force_inline proc "contextless" (label: string) -> String {
	return String{chars = raw_data(label), length = i32(len(label))}
}

ID :: #force_inline proc "contextless" (label: string, index: u32 = 0) -> ElementId {
	return(
		_HashStringWithOffset(MakeString(label), index, 0) if index != 0 else _HashString(MakeString(label), 0) \
	)
}

ID_LOCAL :: #force_inline proc "contextless" (label: string, index: u32 = 0) -> ElementId {
	return _HashStringWithOffset(MakeString(label), index, GetOpenElementId())
}
