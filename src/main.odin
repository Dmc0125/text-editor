package main

import "base:runtime"
import "core:c"
import "core:container/intrusive/list"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/slashpath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sys/windows"
import "core:text/regex"
import "core:time"
import "core:unicode/utf8"

import SDL "vendor:sdl2"
import TTF "vendor:sdl2/ttf"

DEFAULT_WINDOW_WIDTH :: 1280
DEFAULT_WINDOW_HEIGHT :: 800

SPACING :: 5
TOP_BAR_HEIGHT :: 40

Focus :: enum {
	FileExplorer,
}

Resizing :: enum {
	None,
	FileExplorer,
}

Context :: struct {
	renderer:                         ^SDL.Renderer,
	window_width, window_height:      i32,
	focus:                            Focus,
	buffers:                          map[string]Buffer,
	shown_buffer:                     string,

	// mouse
	resizing:                         Resizing,
	left_btn_down:                    bool,
	cursor:                           ^SDL.Cursor,
	mouse_x:                          i32,

	// fonts
	font_small:                       ^Font,
	font_code:                        ^Font,

	// global colors
	separator_color:                  SDL.Color,

	// file explorer colors
	file_explorer_bg_color:           SDL.Color,
	file_explorer_project_name_color: SDL.Color,
	file_explorer_file_color:         SDL.Color,
	file_explorer_directory_color:    SDL.Color,

	// editor colors
	editor_top_bar_bg_color:          SDL.Color,
	editor_file_name_text_color:      SDL.Color,
	editor_bg_color:                  SDL.Color,
	editor_text_color:                SDL.Color,
	editor_line_number_color:         SDL.Color,
}

Font :: struct {
	font:                    ^TTF.Font,
	char_height, char_width: i32,
}

font_load :: proc(font: ^Font, path: string, size: int) -> bool {
	font.font = TTF.OpenFont(strings.clone_to_cstring(path, context.temp_allocator), c.int(size))
	if font.font == nil {
		return false
	}

	font.char_height = i32(TTF.FontHeight(font.font))

	if TTF.GlyphMetrics32(font.font, 'A', nil, nil, nil, nil, &font.char_width) != 0 {
		return false
	}
	font.char_width = i32(f32(font.char_width) * 1.25)

	return true
}

font_destroy :: proc(font: ^Font) {
	TTF.CloseFont(font.font)
}

File :: struct {}

Directory :: struct {
	is_open: bool,
}

FileExplorerNode :: struct {
	is_shown:     bool,
	parent_path:  string,
	name:         string,
	path:         string,
	data:         union {
		File,
		Directory,
	},

	// ui
	using rect:   SDL.Rect,
	hover_rect:   SDL.Rect,
	text_texture: ^SDL.Texture,
}

file_explorer_node_create_texture :: proc(ctx: ^Context, node: ^FileExplorerNode) -> bool {
	color: SDL.Color
	switch f in node.data {
	case File:
		color = ctx.file_explorer_file_color
	case Directory:
		color = ctx.file_explorer_directory_color
	}

	cname := strings.clone_to_cstring(node.name, allocator = context.temp_allocator)
	surface := TTF.RenderUTF8_Blended(ctx.font_small.font, cname, color)
	if surface == nil {
		return false
	}
	defer SDL.FreeSurface(surface)
	node.w = surface.w
	node.h = surface.h

	// render text
	node.text_texture = SDL.CreateTextureFromSurface(ctx.renderer, surface)
	if node.text_texture == nil {
		return false
	}

	return true
}

FileExplorer :: struct {
	// ui
	shown:                       bool,
	min_w, max_w:                i32,
	width_with_overflow:         i32,
	using rect:                  SDL.Rect,
	border_right_rect:           SDL.Rect,
	border_right_hover_rect:     SDL.Rect,


	// project name
	project_name:                string,
	project_name_text_rect:      SDL.Rect,
	project_name_text_texture:   ^SDL.Texture,
	project_name_separator_rect: SDL.Rect,

	// nodes
	hover_node_path:             string,
	nodes:                       [dynamic]FileExplorerNode,
	node_line_idx:               int,
	shown_nodes_count:           int,
}

file_explorer_init :: proc(ctx: ^Context, fe: ^FileExplorer) -> string {
	fe.shown = true
	fe.w = 200
	fe.width_with_overflow = fe.w
	fe.min_w = 150
	fe.max_w = 400

	load_dir_entries :: proc(path: string) -> ([]os.File_Info, string) {
		handle, err := os.open(path)
		if err != nil {
			return nil, fmt.tprintln("failed to open current directory: ", err)
		}
		defer os.close(handle)

		files: []os.File_Info
		files, err = os.read_dir(handle, 100)
		if err != nil {
			return nil, fmt.tprintln("failed to read dir: ", err)
		}

		return files, ""
	}

	cwd := os.get_current_directory()
	fe.project_name = slashpath.base(cwd)

	{ 	// create project name texture
		cname := strings.clone_to_cstring(fe.project_name, allocator = context.temp_allocator)
		surface := TTF.RenderUTF8_Blended(
			ctx.font_small.font,
			cname,
			ctx.file_explorer_project_name_color,
		)
		if surface == nil {
			return fmt.tprintln("failed to create project name texture: ", SDL.GetErrorString())
		}
		defer SDL.FreeSurface(surface)

		fe.project_name_text_rect.w = surface.w
		fe.project_name_text_rect.h = surface.h

		// render text
		fe.project_name_text_texture = SDL.CreateTextureFromSurface(ctx.renderer, surface)
		if fe.project_name_text_texture == nil {
			return fmt.tprintln("failed to create project name texture: ", SDL.GetErrorString())
		}
	}


	entries, err := load_dir_entries(cwd)
	if err != "" {
		return err
	}

	fe.shown_nodes_count = len(entries)

	create_node :: proc(
		ctx: ^Context,
		entry: os.File_Info,
		dir: string,
		is_shown: bool,
		allocator := context.allocator,
	) -> (
		FileExplorerNode,
		bool,
	) {
		node := FileExplorerNode {
			is_shown    = is_shown,
			parent_path = dir,
			name        = entry.name,
			path        = entry.fullpath,
		}

		if entry.is_dir {
			node.data = Directory{}
		} else {
			node.data = File{}
		}

		if !file_explorer_node_create_texture(ctx, &node) {
			return FileExplorerNode{}, false
		}

		return node, true
	}

	stack := make([dynamic]FileExplorerNode, allocator = context.temp_allocator)
	#reverse for entry in entries {
		node, ok := create_node(ctx, entry, "", true)
		if !ok {
			return fmt.tprintln("failed to create node: ", SDL.GetErrorString())
		}
		append(&stack, node)
	}

	for len(stack) > 0 {
		n := pop(&stack)
		append(&fe.nodes, n)

		#partial switch _ in n.data {
		case Directory:
			entries, err := load_dir_entries(n.path)
			if err != "" {
				return err
			}
			#reverse for entry in entries {
				node, ok := create_node(ctx, entry, n.path, false)
				if !ok {
					return fmt.tprintln("failed to create node: ", SDL.GetErrorString())
				}
				append(&stack, node)
			}
		}
	}

	return ""
}

file_explorer_layout :: proc(ctx: ^Context, fe: ^FileExplorer) {
	if !fe.shown {
		return
	}

	X_SPACING :: SPACING * 2

	fe.h = ctx.window_height

	{ 	// border right
		BORDER_OVERLAP :: 5
		r := SDL.Rect {
			x = fe.x + fe.w,
			y = fe.y,
			w = 1,
			h = fe.h,
		}
		fe.border_right_rect = r
		hr := SDL.Rect {
			x = r.x - BORDER_OVERLAP,
			y = r.y,
			w = r.w + BORDER_OVERLAP * 2,
			h = r.h,
		}
		fe.border_right_hover_rect = hr
	}

	{ 	// project name
		h := fe.project_name_text_rect.h
		fe.project_name_text_rect.x = fe.x + X_SPACING
		fe.project_name_text_rect.y = TOP_BAR_HEIGHT / 2 - h / 2
	}

	// project name separator
	sep_r := SDL.Rect{fe.x, TOP_BAR_HEIGHT, fe.w, 1}
	fe.project_name_separator_rect = sep_r
	y := TOP_BAR_HEIGHT + sep_r.h + SPACING

	// nodes

	// each node has spacing / 2 padding on top and bottom
	NODE_PADDING :: i32(SPACING / 2)

	for &node in &fe.nodes {
		if !node.is_shown {
			continue
		}
		node.hover_rect = {fe.x, y, fe.w, node.rect.h + SPACING}
		node.rect.x = fe.x + X_SPACING
		node.rect.y = y + NODE_PADDING

		y += node.hover_rect.h
	}
}

file_explorer_toggle_node_children :: proc(fe: ^FileExplorer, parent_i: int, parent_path: string) {
	for pi := parent_i + 1; pi < len(fe.nodes); pi += 1 {
		fn := &fe.nodes[pi]
		if fn.parent_path == parent_path {
			fn.is_shown = !fn.is_shown
			if fn.is_shown {
				fe.shown_nodes_count += 1
			} else {
				fe.shown_nodes_count -= 1
			}
		} else {
			break
		}
	}
}

file_explorer_handle_keydown :: proc(
	ctx: ^Context,
	fe: ^FileExplorer,
	event: SDL.KeyboardEvent,
) -> bool {
	#partial switch event.keysym.sym {
	case .j:
		// down
		if fe.node_line_idx < fe.shown_nodes_count - 1 {
			fe.node_line_idx += 1
			return true
		}
	case .k:
		// up
		if fe.node_line_idx > 0 {
			fe.node_line_idx -= 1
			return true
		}
	case .b:
		if .LCTRL in event.keysym.mod {
			fe.shown = !fe.shown
			return true
		}
	case .RETURN:
		// find focused
		focused_path: string
		focused_i: int
		focused_dir: bool
		l_idx := 0
		for file_node, i in fe.nodes {
			if l_idx == fe.node_line_idx && file_node.is_shown {
				focused_path, focused_i = file_node.path, i
				_, focused_dir = file_node.data.(Directory)
				break
			}
			if !file_node.is_shown {
				continue
			}
			l_idx += 1
		}

		if focused_dir {
			// toggle children
			file_explorer_toggle_node_children(fe, focused_i, focused_path)
			file_explorer_layout(ctx, fe)
		} else {
			// load buffer
		}

		return true
	}

	return false
}

BufferLine :: struct {
	number:       i32,
	runes:        [dynamic]rune,
	width:        i32,
	texture:      ^SDL.Texture,
	line_surface: ^SDL.Surface,
	line_texture: ^SDL.Texture,
}

buffer_line_create_texture :: proc(
	ctx: ^Context,
	buffer_line: ^BufferLine,
	line_number: i32,
	line_number_bar_width: i32,
) -> bool {
	BUFFER_SPACING :: SPACING * 2

	buffer_line.width = line_number_bar_width + BUFFER_SPACING
	for rune in buffer_line.runes {
		advance: c.int
		if TTF.GlyphMetrics32(ctx.font_code.font, rune, nil, nil, nil, nil, &advance) != 0 {
			return false
		}
		buffer_line.width += advance
	}

	if buffer_line.texture == nil {
		buffer_line.texture = SDL.CreateTexture(
			ctx.renderer,
			.RGBA8888,
			.TARGET,
			buffer_line.width,
			ctx.font_code.char_height,
		)
		if buffer_line.texture == nil {
			return false
		}
		if SDL.SetTextureBlendMode(buffer_line.texture, .BLEND) != 0 {
			return false
		}
	}

	if SDL.SetRenderTarget(ctx.renderer, buffer_line.texture) != 0 {
		return false
	}
	defer SDL.SetRenderTarget(ctx.renderer, nil)

	// clear
	if SDL.SetRenderDrawColor(ctx.renderer, expand_values(ctx.editor_bg_color)) != 0 {
		return false
	}
	if SDL.RenderClear(ctx.renderer) != 0 {
		return false
	}

	// render

	{ 	// line number
		line_number := fmt.ctprintf("%d", line_number)
		if SDL.SetRenderDrawColor(ctx.renderer, expand_values(ctx.editor_line_number_color)) != 0 {
			return false
		}
		line_number_surface := TTF.RenderUTF8_Blended(
			ctx.font_code.font,
			line_number,
			ctx.editor_line_number_color,
		)
		if line_number_surface == nil {
			return false
		}
		defer SDL.FreeSurface(line_number_surface)

		texture := SDL.CreateTextureFromSurface(ctx.renderer, line_number_surface)
		if texture == nil {
			return false
		}
		defer SDL.DestroyTexture(texture)

		if SDL.SetTextureBlendMode(texture, .BLEND) != 0 {
			return false
		}

		r := SDL.Rect {
			x = BUFFER_SPACING,
			w = line_number_surface.w,
			h = line_number_surface.h,
		}
		if SDL.RenderCopy(ctx.renderer, texture, nil, &r) != 0 {
			return false
		}
	}

	// line
	if len(buffer_line.runes) > 0 {
		if SDL.SetRenderDrawColor(ctx.renderer, expand_values(ctx.editor_text_color)) != 0 {
			return false
		}
		line := utf8.runes_to_string(buffer_line.runes[:], allocator = context.temp_allocator)
		cline := strings.clone_to_cstring(line, allocator = context.temp_allocator)

		surface := TTF.RenderUTF8_Blended(ctx.font_code.font, cline, ctx.editor_text_color)
		if surface == nil {
			return false
		}
		defer SDL.FreeSurface(surface)

		texture := SDL.CreateTextureFromSurface(ctx.renderer, surface)
		if texture == nil {
			return false
		}
		defer SDL.DestroyTexture(texture)

		r := SDL.Rect {
			x = line_number_bar_width + BUFFER_SPACING,
			w = surface.w,
			h = surface.h,
		}
		if SDL.RenderCopy(ctx.renderer, texture, nil, &r) != 0 {
			return false
		}
	}

	buffer_line.number = line_number

	return true
}

Buffer :: struct {
	name:                             string,
	name_texture:                     ^SDL.Texture,
	name_texture_width:               i32,
	cursor_line_idx, cursor_char_idx: int,
	lines:                            [dynamic]BufferLine,
}

buffer_init :: proc(
	ctx: ^Context,
	buffer: ^Buffer,
	name: string,
	file_data: []byte,
	line_number_bar_width: i32,
	allocator: runtime.Allocator = context.allocator,
) -> bool {
	context.allocator = allocator
	buffer.name = name

	{ 	// create name texture
		cname := strings.clone_to_cstring(name, allocator = context.temp_allocator)
		surface := TTF.RenderUTF8_Blended(
			ctx.font_small.font,
			cname,
			ctx.editor_file_name_text_color,
		)
		if surface == nil {
			return false
		}
		defer SDL.FreeSurface(surface)

		buffer.name_texture_width = surface.w

		buffer.name_texture = SDL.CreateTextureFromSurface(ctx.renderer, surface)
		if buffer.name_texture == nil {
			return false
		}
	}

	// lines

	buffer.lines = make([dynamic]BufferLine)

	if len(file_data) == 0 {
		l := BufferLine {
			runes = make([dynamic]rune),
		}
		buffer_line_create_texture(ctx, &l, 1, line_number_bar_width) or_return
		append(&buffer.lines, l)
		return true
	}

	line: BufferLine
	line.runes = make([dynamic]rune)
	line_number: i32 = 1

	for c in string(file_data) {
		switch c {
		case '\n':
			// append line
			buffer_line_create_texture(ctx, &line, line_number, line_number_bar_width) or_return
			append(&buffer.lines, line)

			// new line
			line_number += 1
			line = BufferLine{}
			line.runes = make([dynamic]rune)
		case '\t':
			append(&line.runes, ' ', ' ')
		case:
			append(&line.runes, c)
		}
	}

	buffer_line_create_texture(ctx, &line, line_number, line_number_bar_width) or_return
	append(&buffer.lines, line)

	return true
}

Editor :: struct {
	using rect:          SDL.Rect,
	top_bar_rect:        SDL.Rect,
	top_bar_border_rect: SDL.Rect,

	//
	buffers:             map[string]Buffer,
	shown_buffer:        string,
}

editor_layout :: proc(ctx: ^Context, editor: ^Editor, file_explorer: ^FileExplorer) {
	// editor panel
	editor.x = file_explorer.border_right_rect.x + file_explorer.border_right_rect.w
	editor.y = 0
	editor.w = ctx.window_width - editor.x
	editor.h = ctx.window_height

	// top bar
	editor.top_bar_rect.x = editor.x
	editor.top_bar_rect.y = editor.y
	editor.top_bar_rect.w = editor.w
	editor.top_bar_rect.h = TOP_BAR_HEIGHT

	// bottom border
	editor.top_bar_border_rect.x = editor.top_bar_rect.x
	editor.top_bar_border_rect.y = editor.top_bar_rect.y + editor.top_bar_rect.h
	editor.top_bar_border_rect.w = editor.top_bar_rect.w
	editor.top_bar_border_rect.h = 1
}

process_event :: proc(
	ctx: ^Context,
	file_explorer: ^FileExplorer,
	event: SDL.Event,
) -> (
	render, quit: bool,
) {
	#partial switch event.type {
	case .TEXTINPUT:

	case .KEYDOWN:
		if ctx.focus == .FileExplorer {
			render = file_explorer_handle_keydown(ctx, file_explorer, event.key)
		}
	case .MOUSEBUTTONDOWN:
		if file_explorer.hover_node_path != "" && file_explorer.shown {
			for n, i in file_explorer.nodes {
				if n.path != file_explorer.hover_node_path || !n.is_shown {
					continue
				}
				switch _ in n.data {
				case Directory:
					file_explorer_toggle_node_children(
						file_explorer,
						i,
						file_explorer.hover_node_path,
					)
					file_explorer_layout(ctx, file_explorer)
				case File:
					// load buffer
					file_data, err := os.read_entire_file_from_filename_or_err(n.path)
					if err != nil {
						fmt.eprintln("unable to read file: ", err)
						return
					}

					buffer: Buffer
					if !buffer_init(
						ctx,
						&buffer,
						n.name,
						file_data,
						ctx.font_code.char_width * 6,
					) {
						fmt.eprintln("failed to init buffer: ", SDL.GetErrorString())
						return
					}

					ctx.buffers[n.path] = buffer
					ctx.shown_buffer = n.path
				}
				render = true
				break
			}
		}
	case .WINDOWEVENT:
		if event.window.event == .SIZE_CHANGED {
			ctx.window_width = event.window.data1
			ctx.window_height = event.window.data2

			file_explorer_layout(ctx, file_explorer)

			render = true
		}
	case .MOUSEWHEEL:
	case .QUIT:
		quit = true
	}

	return
}

process_mouse_hover :: proc(ctx: ^Context, fe: ^FileExplorer) -> (render: bool) {
	mouse_x, mouse_y: c.int = 0, 0
	btn := SDL.GetMouseState(&mouse_x, &mouse_y)
	left_btn_down := btn == SDL.BUTTON_LEFT

	defer {
		ctx.mouse_x = mouse_x
		ctx.left_btn_down = left_btn_down
	}

	// resize

	#partial switch ctx.resizing {
	case .FileExplorer:
		x_diff := ctx.mouse_x - mouse_x
		switch {
		case x_diff < 0:
			// direction is right
			fe.width_with_overflow -= x_diff
		case x_diff > 0:
			// direction is left
			fe.width_with_overflow -= x_diff
		}

		fe.w = clamp(fe.width_with_overflow, fe.min_w, fe.max_w)
		render = true

		file_explorer_layout(ctx, fe)

		// stop resizing
		if ctx.left_btn_down && !left_btn_down {
			fe.width_with_overflow = fe.w
			ctx.resizing = .None
		}
		return
	}


	// hover

	if fe.hover_node_path != "" {
		render = true
	}
	fe.hover_node_path = ""

	if fe.shown {
		// hover

		// border right
		inside_border_hover := false
		{
			x := fe.border_right_hover_rect.x
			max_x := x + fe.border_right_hover_rect.w
			inside_border_hover = mouse_x > x && mouse_x < max_x
		}

		if inside_border_hover {
			if ctx.cursor == nil {
				ctx.cursor = SDL.CreateSystemCursor(.SIZEWE)
				SDL.SetCursor(ctx.cursor)
			}

			if !ctx.left_btn_down && left_btn_down {
				ctx.resizing = .FileExplorer
			}

			render = true
			return
		} else {
			if ctx.cursor != nil {
				SDL.SetCursor(nil)
				SDL.FreeCursor(ctx.cursor)
				ctx.cursor = nil
			}
		}

		// nodes

		fe_max_x, fe_max_y := fe.x + fe.w, fe.y + fe.h
		inside_file_explorer_x := mouse_x > fe.x && mouse_x < fe_max_x
		inside_file_explorer_y := mouse_y > fe.y && mouse_y < fe_max_y

		if inside_file_explorer_x && inside_file_explorer_y {
			// inside file explorer
			if len(fe.nodes) > 0 {
				for &n in &fe.nodes {
					if !n.is_shown {
						continue
					}
					if mouse_y > n.hover_rect.y && mouse_y < n.hover_rect.y + n.hover_rect.h {
						fe.hover_node_path = n.path
						render = true
						break
					}
				}
			}
		}
	}

	return
}


main :: proc() {
	// init

	if SDL.Init(SDL.INIT_VIDEO) != 0 {
		fmt.eprintln("failed to init SDL: ", SDL.GetErrorString())
		return
	}

	ctx := Context {
		window_width  = DEFAULT_WINDOW_WIDTH,
		window_height = DEFAULT_WINDOW_HEIGHT,
		buffers       = make(map[string]Buffer),
	}

	window := SDL.CreateWindow(
		"Text editor",
		SDL.WINDOWPOS_CENTERED,
		SDL.WINDOWPOS_CENTERED,
		ctx.window_width,
		ctx.window_height,
		{.RESIZABLE},
	)
	if window == nil {
		fmt.eprintln("failed to create window: ", SDL.GetErrorString())
		return
	}

	ctx.renderer = SDL.CreateRenderer(window, -1, {})
	if ctx.renderer == nil {
		fmt.eprintln("failed to create renderer: ", SDL.GetErrorString())
		return
	}

	// load fonts

	if TTF.Init() != 0 {
		fmt.eprintln("failed to init ttf: ", SDL.GetErrorString())
		return
	}

	FONT_DEFAULT :: "fonts/JetBrainsMono-Regular.ttf"

	font_small, font_code: Font
	if !font_load(&font_small, FONT_DEFAULT, 14) {
		fmt.eprintln("failed to load font_small: ", SDL.GetErrorString())
		return
	}
	if !font_load(&font_code, FONT_DEFAULT, 16) {
		fmt.eprintln("failed to load font_code: ", SDL.GetErrorString())
		return
	}
	ctx.font_small = &font_small
	ctx.font_code = &font_code

	// colors

	ctx.separator_color = SDL.Color{80, 80, 80, 255}

	ctx.file_explorer_bg_color = SDL.Color{30, 30, 30, 255}
	ctx.file_explorer_project_name_color = SDL.Color{255, 255, 255, 255}
	ctx.file_explorer_file_color = SDL.Color{255, 255, 255, 255}
	ctx.file_explorer_directory_color = SDL.Color{150, 150, 255, 255}

	ctx.editor_top_bar_bg_color = ctx.file_explorer_bg_color
	ctx.editor_file_name_text_color = SDL.Color{255, 255, 255, 255}
	ctx.editor_text_color = SDL.Color{255, 255, 255, 255}
	ctx.editor_line_number_color = SDL.Color{150, 150, 150, 255}
	ctx.editor_bg_color = SDL.Color{20, 20, 20, 255}


	// file explorer

	file_explorer: FileExplorer
	if err := file_explorer_init(&ctx, &file_explorer); err != "" {
		fmt.eprintln(err)
		return
	}
	file_explorer_layout(&ctx, &file_explorer)

	// loop

	render := true
	loop: for {
		// input

		input_duration: time.Duration

		event: SDL.Event
		if !render && SDL.WaitEventTimeout(&event, 500) {
			input_start := time.tick_now()

			quit: bool
			if render, quit = process_event(&ctx, &file_explorer, event); quit {
				break loop
			}

			for SDL.PollEvent(&event) {
				r, quit := process_event(&ctx, &file_explorer, event)
				if quit {
					break loop
				}
				render = render || r
			}

			render = render || process_mouse_hover(&ctx, &file_explorer)

			input_duration = time.tick_since(input_start)
		}

		fmt.println("input duration: ", input_duration)

		// render

		render_duration: time.Duration

		if render {
			render_start := time.tick_now()

			// clear screen
			SDL.SetRenderDrawColor(ctx.renderer, 0, 0, 0, 255)
			if SDL.RenderClear(ctx.renderer) != 0 {
				fmt.eprintln("failed to clear screen: ", SDL.GetErrorString())
				return
			}

			if file_explorer.shown {
				// render file explorer

				// render sidebar
				SDL.SetRenderDrawColor(ctx.renderer, expand_values(ctx.file_explorer_bg_color))
				if SDL.RenderFillRect(ctx.renderer, &file_explorer.rect) != 0 {
					fmt.eprintln("failed to render file explorer: ", SDL.GetErrorString())
					return
				}

				{ 	// render project name
					dr := file_explorer.project_name_text_rect
					sr := SDL.Rect {
						w = file_explorer.w - dr.x,
						h = dr.h,
					}
					dr.w = min(sr.w, dr.w)
					if SDL.RenderCopy(
						   ctx.renderer,
						   file_explorer.project_name_text_texture,
						   &sr,
						   &dr,
					   ) !=
					   0 {
						fmt.eprintln("failed to render file explorer: ", SDL.GetErrorString())
						return
					}
				}

				{ 	// render file name separator
					x, y, w, h := expand_values(file_explorer.project_name_separator_rect)
					SDL.SetRenderDrawColor(ctx.renderer, expand_values(ctx.separator_color))
					if SDL.RenderDrawLine(ctx.renderer, x, y, x + w, y) != 0 {
						fmt.eprintln(
							"failed to render file name separator: ",
							SDL.GetErrorString(),
						)
						return
					}
				}

				// render nodes
				node_idx := 0
				for n in file_explorer.nodes {
					if !n.is_shown {
						continue
					}

					// hover
					if n.path == file_explorer.hover_node_path {
						SDL.SetRenderDrawColor(ctx.renderer, 80, 80, 80, 255)
						r := n.hover_rect
						if SDL.RenderFillRect(ctx.renderer, &r) != 0 {
							fmt.eprintln("failed to render file explorer: ", SDL.GetErrorString())
							return
						}
						// selected
					} else if node_idx == file_explorer.node_line_idx {
						SDL.SetRenderDrawColor(ctx.renderer, 50, 50, 50, 255)
						r := n.hover_rect
						if SDL.RenderFillRect(ctx.renderer, &r) != 0 {
							fmt.eprintln("failed to render file explorer: ", SDL.GetErrorString())
							return
						}
					}

					node_idx += 1

					// clip the text to the width of the file explorer
					dr := n.rect
					sr := SDL.Rect {
						w = file_explorer.w - dr.x,
						h = dr.h,
					}
					dr.w = min(sr.w, n.w)
					if SDL.RenderCopy(ctx.renderer, n.text_texture, &sr, &dr) != 0 {
						fmt.eprintln("failed to render file explorer: ", SDL.GetErrorString())
						return
					}
				}

				{ 	// render right border
					x, y, w, h := expand_values(file_explorer.rect)
					SDL.SetRenderDrawColor(ctx.renderer, expand_values(ctx.separator_color))
					if SDL.RenderDrawLine(ctx.renderer, x + w, y, x + w + 1, y + h) != 0 {
						fmt.eprintln("failed to render file explorer: ", SDL.GetErrorString())
						return
					}
				}
			}

			// render editor

			if ctx.shown_buffer != "" {
				r := SDL.Rect{}
				if file_explorer.shown {
					r.x = file_explorer.x + file_explorer.w + file_explorer.border_right_rect.w
				}
				r.w = ctx.window_width - r.x
				r.h = ctx.window_height

				SDL.SetRenderDrawColor(ctx.renderer, expand_values(ctx.editor_bg_color))
				if SDL.RenderFillRect(ctx.renderer, &r) != 0 {
					fmt.eprintln("failed to render editor: ", SDL.GetErrorString())
					return
				}

				// top bar

				top_bar_rect := SDL.Rect {
					x = r.x,
					y = r.y,
					w = r.w,
					h = 40,
				}
				SDL.SetRenderDrawColor(ctx.renderer, expand_values(ctx.editor_top_bar_bg_color))
				if SDL.RenderFillRect(ctx.renderer, &top_bar_rect) != 0 {
					fmt.eprintln("failed to render editor: ", SDL.GetErrorString())
					return
				}

				SDL.SetRenderDrawColor(ctx.renderer, expand_values(ctx.separator_color))
				if SDL.RenderDrawLine(
					   ctx.renderer,
					   top_bar_rect.x,
					   top_bar_rect.y + top_bar_rect.h,
					   top_bar_rect.x + top_bar_rect.w,
					   top_bar_rect.y + top_bar_rect.h,
				   ) !=
				   0 {
					fmt.eprintln("failed to render editor: ", SDL.GetErrorString())
					return
				}

				// file

				buffer := ctx.buffers[ctx.shown_buffer]
				spacing: i32 = 10

				{ 	// file name
					r := SDL.Rect {
						x = top_bar_rect.x + spacing,
						y = top_bar_rect.y + top_bar_rect.h / 2 - font_small.char_height / 2,
						w = buffer.name_texture_width,
						h = font_small.char_height,
					}
					if SDL.RenderCopy(ctx.renderer, buffer.name_texture, nil, &r) != 0 {
						fmt.eprintln("failed to render editor: ", SDL.GetErrorString())
						return
					}
				}

				{ 	// buffer
					line_rect := SDL.Rect {
						x = top_bar_rect.x + spacing,
						y = top_bar_rect.h + spacing,
						h = font_code.char_height,
					}

					for line, line_idx in buffer.lines {
						if line_rect.y > r.h {
							break
						}
						line_rect.w = line.width

						if SDL.RenderCopy(ctx.renderer, line.texture, nil, &line_rect) != 0 {
							fmt.eprintln("failed to render editor: ", SDL.GetErrorString())
							return
						}

						line_rect.y += font_code.char_height
					}
				}

			}

			// render

			SDL.RenderPresent(ctx.renderer)

			render_duration = time.tick_since(render_start)
		}


		SDL.SetWindowTitle(
			window,
			fmt.ctprintf(
				"Text Editor - input time %s - render time: %s",
				input_duration,
				render_duration,
			),
		)
		render = false

		free_all(context.temp_allocator)
	}
}
