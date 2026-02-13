package main

import "base:runtime"
import "core:c"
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

fill_rect :: proc(renderer: ^SDL.Renderer, rect: ^SDL.Rect, color: SDL.Color) -> (ok: bool) {
	if ok = SDL.SetRenderDrawColor(renderer, expand_values(color)) == 0; !ok {
		return
	}
	ok = SDL.RenderFillRect(renderer, rect) == 0
	return
}

render_line :: proc(ctx: ^Context, font: ^Font, text: string, rect: SDL.Rect) -> bool {
	r := rect

	for ch in text {
		chr := font_get_glyph_rect(ctx, font, ch) or_return
		r.w = chr.w
		r.h = chr.h

		if SDL.RenderCopy(ctx.renderer, font.glyph_atlas, &chr, &r) != 0 {
			return false
		}
		r.x += r.w
	}

	return true
}

Focus :: enum {
	FileExplorer,
	Buffer,
}

Resizing :: enum {
	None,
	FileExplorer,
}

GlobalKeyLeader :: enum {
	None,
	CtrlW,
}

Context :: struct {
	renderer:                         ^SDL.Renderer,
	window_width, window_height:      i32,
	focus:                            Focus,
	key_leader:                       GlobalKeyLeader,
	key_leader_set_at:                time.Time,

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
	font:                                  ^TTF.Font,
	char_height, char_width:               i32,
	glyph_atlas:                           ^SDL.Texture,
	glyph_atlas_x, glyph_atlas_y:          i32,
	glyph_atlas_width, glyph_atlas_height: i32,
	glyph_sources:                         map[rune]SDL.Rect,
}

font_load :: proc(ctx: ^Context, font: ^Font, path: string, size: int) -> bool {
	font.font = TTF.OpenFont(strings.clone_to_cstring(path, context.temp_allocator), c.int(size))
	if font.font == nil {
		return false
	}

	font.char_height = i32(TTF.FontHeight(font.font))

	// default glyphs
	FIRST_GLYPH :: 32
	DEFAULT_GLYPHS_COUNT :: 127 - FIRST_GLYPH // 96 glyphs
	surfaces: [DEFAULT_GLYPHS_COUNT]^SDL.Surface
	total_width: i32 = 0

	for i in FIRST_GLYPH ..< 127 {
		surface := TTF.RenderGlyph32_Blended(font.font, rune(i), SDL.Color{255, 255, 255, 255})
		if surface == nil {
			return false
		}
		surfaces[i - FIRST_GLYPH] = surface
		total_width += surface.w

		font.char_width = max(font.char_width, surface.w)
	}

	font.glyph_atlas_width = total_width + 20 // total_width + 20 padding in case the font is not monospace
	font.glyph_atlas_height = font.char_height * 12 // 12 rows * 96 glypgs = 1152 characters
	font.glyph_atlas = SDL.CreateTexture(
		ctx.renderer,
		.ARGB8888,
		.TARGET,
		font.glyph_atlas_width,
		font.glyph_atlas_height,
	)
	if font.glyph_atlas == nil {
		return false
	}

	if SDL.SetTextureBlendMode(font.glyph_atlas, .BLEND) != 0 {
		return false
	}

	x: i32 = 0
	for s, i in surfaces {
		defer SDL.FreeSurface(s)

		r := SDL.Rect{x, 0, s.w, s.h}
		if SDL.UpdateTexture(font.glyph_atlas, &r, s.pixels, s.pitch) != 0 {
			return false
		}

		font.glyph_sources[rune(i + FIRST_GLYPH)] = r
		x += s.w
	}

	font.glyph_atlas_y = 1

	return true
}

font_get_glyph_rect :: proc(ctx: ^Context, font: ^Font, ch: rune) -> (r: SDL.Rect, ok: bool) {
	r, ok = font.glyph_sources[ch]
	if ok {
		return
	}

	surface := TTF.RenderGlyph32_Blended(font.font, ch, SDL.Color{255, 255, 255, 255})
	if surface == nil {
		return
	}
	defer SDL.FreeSurface(surface)

	r = SDL.Rect {
		x = font.glyph_atlas_x,
		y = font.glyph_atlas_y,
		w = surface.w,
		h = surface.h,
	}

	if r.x + r.w > font.glyph_atlas_width {
		font.glyph_atlas_x = 0
		font.glyph_atlas_y += 1
		r.x = 0
		r.y = font.glyph_atlas_y
	} else {
		font.glyph_atlas_x += r.w
	}

	font.glyph_sources[ch] = r
	ok = SDL.UpdateTexture(font.glyph_atlas, &r, surface.pixels, surface.pitch) == 0
	return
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
	editor: ^Editor,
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
			file_explorer_layout(ctx, fe)
			editor_layout(ctx, editor, fe)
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
			node := fe.nodes[focused_i]
			editor_load_buffer(ctx, editor, &node)
			editor_layout(ctx, editor, fe)
			ctx.focus = .Buffer
		}

		return true
	}

	return false
}

Buffer :: struct {
	name:                             string,
	name_texture:                     ^SDL.Texture,
	name_texture_rect:                SDL.Rect,
	cursor_line_idx, cursor_char_idx: int,
	prev_line_cursor_char_idx:        int,
	lines:                            [dynamic][dynamic]rune,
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

		buffer.name_texture_rect.w = surface.w
		buffer.name_texture_rect.h = surface.h

		buffer.name_texture = SDL.CreateTextureFromSurface(ctx.renderer, surface)
		if buffer.name_texture == nil {
			return false
		}
	}

	// lines

	buffer.lines = make([dynamic][dynamic]rune)

	if len(file_data) == 0 {
		l := make([dynamic]rune)
		append(&buffer.lines, l)
		return true
	}

	line := make([dynamic]rune)

	for c in string(file_data) {
		switch c {
		case '\n':
			append(&buffer.lines, line)
			line = make([dynamic]rune)
		case '\t':
			append(&line, ' ', ' ')
		case:
			append(&line, c)
		}
	}

	append(&buffer.lines, line)
	return true
}

buffer_process_keydown :: proc(event: SDL.KeyboardEvent, editor: ^Editor) -> (render: bool) {
	buffer := editor.buffers[editor.shown_buffer]
	defer {
		if render {
			editor.buffers[editor.shown_buffer] = buffer
		}
	}

	switch editor.mode {
	case .Insert:
		#partial switch event.keysym.sym {
		case .ESCAPE:
			editor.mode = .Normal
			render = true
		case .RETURN:
			line := &buffer.lines[buffer.cursor_line_idx]
			new_line: [dynamic]rune

			if buffer.cursor_char_idx < len(line) {
				new_line = make([dynamic]rune, len(line) - buffer.cursor_char_idx)
				#reverse for ch, i in line do if i >= buffer.cursor_char_idx {
					nli := i - buffer.cursor_char_idx
					new_line[nli] = pop(line)
				}
			} else {
				new_line = make([dynamic]rune)
			}

			buffer.cursor_line_idx += 1
			buffer.cursor_char_idx = 0

			inject_at(&buffer.lines, buffer.cursor_line_idx, new_line)
			render = true
		case .BACKSPACE:
			line := &buffer.lines[buffer.cursor_line_idx]
			if len(line) > 0 {
				if buffer.cursor_char_idx > 0 {
					// delete char
					if buffer.cursor_char_idx == len(line) {
						pop(line)
					} else {
						ordered_remove(line, buffer.cursor_char_idx - 1)
					}
					buffer.cursor_char_idx -= 1
					render = true
				} else if buffer.cursor_line_idx > 0 {
					// merge lines
					buffer.cursor_line_idx -= 1
					prev_line := &buffer.lines[buffer.cursor_line_idx]
					buffer.cursor_char_idx = len(prev_line)

					for ch in line {
						append(prev_line, ch)
					}

					ordered_remove(&buffer.lines, buffer.cursor_line_idx + 1)
					render = true
				}
			} else if len(buffer.lines) > 0 && buffer.cursor_line_idx > 0 {
				ordered_remove(&buffer.lines, buffer.cursor_line_idx)
				buffer.cursor_line_idx -= 1
				buffer.cursor_char_idx = len(buffer.lines[buffer.cursor_line_idx])
				render = true
			}
		}
	case .Normal:
		#partial switch event.keysym.sym {
		case .h:
			// left
			switch {
			case buffer.cursor_char_idx > 0:
				buffer.cursor_char_idx -= 1
				buffer.prev_line_cursor_char_idx = buffer.cursor_char_idx
				render = true
			case buffer.cursor_line_idx > 0:
				buffer.cursor_line_idx -= 1
				buffer.prev_line_cursor_char_idx = buffer.cursor_char_idx
				buffer.cursor_char_idx = len(buffer.lines[buffer.cursor_line_idx])
				render = true
			}
		case .l:
			// right
			switch {
			case buffer.cursor_char_idx < len(buffer.lines[buffer.cursor_line_idx]):
				buffer.cursor_char_idx += 1
				buffer.prev_line_cursor_char_idx = buffer.cursor_char_idx
				render = true
			case buffer.cursor_line_idx < len(buffer.lines) - 1:
				buffer.cursor_line_idx += 1
				buffer.prev_line_cursor_char_idx = buffer.cursor_char_idx
				buffer.cursor_char_idx = 0
				render = true
			}
		case .j:
			// down
			if buffer.cursor_line_idx < len(buffer.lines) - 1 {
				buffer.cursor_line_idx += 1
				buffer.cursor_char_idx = min(
					len(buffer.lines[buffer.cursor_line_idx]),
					buffer.prev_line_cursor_char_idx,
				)
				render = true
			}
		case .k:
			// up
			if buffer.cursor_line_idx > 0 {
				buffer.cursor_line_idx -= 1
				buffer.cursor_char_idx = min(
					len(buffer.lines[buffer.cursor_line_idx]),
					buffer.prev_line_cursor_char_idx,
				)
				render = true
			}
		case .i:
			editor.mode = .Insert
			editor.prev_key_timestamp = event.timestamp
			render = true
		}
	}

	return
}

EditorMode :: enum {
	Normal,
	Insert,
}

Editor :: struct {
	using rect:         SDL.Rect,
	line_number_bar_w:  i32,
	buffer_x, buffer_y: i32,

	//
	buffers:            map[string]Buffer,
	shown_buffer:       string,
	mode:               EditorMode,
	prev_key_timestamp: u32,
}

BUFFER_SPACING :: SPACING * 2

editor_layout :: proc(ctx: ^Context, editor: ^Editor, file_explorer: ^FileExplorer) {
	// editor panel
	if file_explorer.shown {
		editor.x = file_explorer.border_right_rect.x + file_explorer.border_right_rect.w
	} else {
		editor.x = 0
	}

	editor.y = 0
	editor.w = ctx.window_width - editor.x
	editor.h = ctx.window_height

	editor.buffer_x = editor.x + BUFFER_SPACING + editor.line_number_bar_w + BUFFER_SPACING
	editor.buffer_y = TOP_BAR_HEIGHT + BUFFER_SPACING

	// buffer
	buffer := editor.buffers[editor.shown_buffer]
	// name
	buffer.name_texture_rect.x = editor.x + BUFFER_SPACING
	buffer.name_texture_rect.y = editor.y + TOP_BAR_HEIGHT / 2 - buffer.name_texture_rect.h / 2
	editor.buffers[editor.shown_buffer] = buffer
}

editor_load_buffer :: proc(ctx: ^Context, editor: ^Editor, node: ^FileExplorerNode) {
	load_file_start := time.tick_now()
	file_data, err := os.read_entire_file_from_filename_or_err(node.path)
	if err != nil {
		fmt.eprintln("unable to read file: ", err)
		return
	}

	fmt.println("load file time: ", time.tick_since(load_file_start))
	buffer_init_start := time.tick_now()

	buffer: Buffer
	if !buffer_init(ctx, &buffer, node.name, file_data, ctx.font_code.char_width * 6) {
		fmt.eprintln("failed to init buffer: ", SDL.GetErrorString())
		return
	}

	fmt.println("buffer init time: ", time.tick_since(buffer_init_start))

	editor.buffers[node.path] = buffer
	editor.shown_buffer = node.path
}

process_event :: proc(
	ctx: ^Context,
	file_explorer: ^FileExplorer,
	editor: ^Editor,
	event: SDL.Event,
) -> (
	render, quit: bool,
) {
	#partial switch event.type {
	case .TEXTINPUT:
		if ctx.focus == .Buffer &&
		   editor.mode == .Insert &&
		   editor.prev_key_timestamp != event.text.timestamp {
			buffer := editor.buffers[editor.shown_buffer]
			t := event.text.text
			ch, _ := utf8.decode_rune_in_bytes(t[:])

			line := &buffer.lines[buffer.cursor_line_idx]
			if len(line) == buffer.cursor_char_idx {
				append(line, ch)
			} else {
				inject_at(line, buffer.cursor_char_idx, ch)
			}

			buffer.cursor_char_idx += 1
			editor.buffers[editor.shown_buffer] = buffer
			render = true
		}
	case .KEYDOWN:
		// leaders and global keys
		#partial switch event.key.keysym.sym {
		case .w:
			if time.since(ctx.key_leader_set_at) < time.Duration(time.Millisecond * 500) {
				switch ctx.focus {
				case .FileExplorer:
					if editor.shown_buffer != "" {
						ctx.focus = .Buffer
					}
				case .Buffer:
					ctx.focus = .FileExplorer
				}
				render = true
				return
			}

			if .LCTRL in event.key.keysym.mod {
				ctx.key_leader = .CtrlW
				ctx.key_leader_set_at = time.now()
				render = true
				return
			}
		}

		switch ctx.focus {
		case .FileExplorer:
			render = file_explorer_handle_keydown(ctx, file_explorer, editor, event.key)
		case .Buffer:
			render = buffer_process_keydown(event.key, editor)
		}
	case .MOUSEBUTTONDOWN:
		if file_explorer.hover_node_path != "" && file_explorer.shown {
			for &n, i in &file_explorer.nodes {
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
					editor_load_buffer(ctx, editor, &n)
					editor_layout(ctx, editor, file_explorer)
				}
				render = true
				break
			}
		} else if editor.shown_buffer != "" {
			font := ctx.font_code

			max_x := editor.buffer_x + editor.w - editor.buffer_x
			max_y := editor.buffer_y + editor.h - editor.buffer_y

			mouse_x, mouse_y := event.button.x, event.button.y
			inside_x := mouse_x > editor.buffer_x && mouse_x < max_x
			inside_y := mouse_y > editor.buffer_y && mouse_y < max_y

			if inside_x && inside_y {
				ctx.focus = .Buffer

				editor_y := mouse_y - editor.buffer_y
				line_idx := int(editor_y / font.char_height)

				buffer := editor.buffers[editor.shown_buffer]
				buffer.cursor_line_idx = line_idx

				buffer_line := buffer.lines[line_idx]
				x := editor.buffer_x

				for ch, i in buffer_line {
					chr, ok := font_get_glyph_rect(ctx, font, ch)
					if !ok {
						assert(false)
					}

					max_x := x + chr.w
					if mouse_x >= x && mouse_x < max_x {
						buffer.cursor_char_idx = i
						editor.buffers[editor.shown_buffer] = buffer
						render = true
						return
					}

					x = max_x
				}

				// not found put cursor at the end of the line
				buffer.cursor_char_idx = len(buffer_line)
				editor.buffers[editor.shown_buffer] = buffer
				render = true
			}
		}
	case .WINDOWEVENT:
		if event.window.event == .SIZE_CHANGED {
			ctx.window_width = event.window.data1
			ctx.window_height = event.window.data2

			file_explorer_layout(ctx, file_explorer)
			editor_layout(ctx, editor, file_explorer)

			render = true
		}
	case .MOUSEWHEEL:
	case .QUIT:
		quit = true
	}

	return
}

process_mouse_hover :: proc(ctx: ^Context, fe: ^FileExplorer, editor: ^Editor) -> (render: bool) {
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
		editor_layout(ctx, editor, fe)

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
	version: SDL.version
	SDL.GetVersion(&version)
	fmt.println(version)

	// init

	if SDL.Init(SDL.INIT_VIDEO) != 0 {
		fmt.eprintln("failed to init SDL: ", SDL.GetErrorString())
		return
	}

	ctx := Context {
		window_width  = DEFAULT_WINDOW_WIDTH,
		window_height = DEFAULT_WINDOW_HEIGHT,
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
	if !font_load(&ctx, &font_small, FONT_DEFAULT, 14) {
		fmt.eprintln("failed to load font_small: ", SDL.GetErrorString())
		return
	}
	if !font_load(&ctx, &font_code, FONT_DEFAULT, 16) {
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

	// editor

	editor: Editor
	editor.buffers = make(map[string]Buffer)
	editor.line_number_bar_w = font_code.char_width * 6
	editor_layout(&ctx, &editor, &file_explorer)


	// loop

	render := true
	loop: for {
		// input

		input_duration: time.Duration

		event: SDL.Event
		if !render && SDL.WaitEventTimeout(&event, 500) {
			input_start := time.tick_now()

			quit: bool
			if render, quit = process_event(&ctx, &file_explorer, &editor, event); quit {
				break loop
			}

			for SDL.PollEvent(&event) {
				r, quit := process_event(&ctx, &file_explorer, &editor, event)
				if quit {
					break loop
				}
				render = render || r
			}

			render = render || process_mouse_hover(&ctx, &file_explorer, &editor)

			input_duration = time.tick_since(input_start)
		}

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

			// editor bg

			SDL.SetRenderDrawColor(ctx.renderer, expand_values(ctx.editor_bg_color))
			if SDL.RenderFillRect(ctx.renderer, &editor.rect) != 0 {
				fmt.eprintln("failed to render editor: ", SDL.GetErrorString())
				return
			}

			if editor.shown_buffer != "" {
				{ 	// top bar
					SDL.SetRenderDrawColor(
						ctx.renderer,
						expand_values(ctx.editor_top_bar_bg_color),
					)
					r := editor.rect
					r.h = TOP_BAR_HEIGHT
					if SDL.RenderFillRect(ctx.renderer, &r) != 0 {
						fmt.eprintln("failed to render editor: ", SDL.GetErrorString())
						return
					}

					// top bar border

					SDL.SetRenderDrawColor(ctx.renderer, expand_values(ctx.separator_color))
					br := SDL.Rect {
						x = r.x,
						w = r.w,
						h = 1,
					}
					br.y = r.y + r.h - br.h
					if SDL.RenderFillRect(ctx.renderer, &br) != 0 {
						fmt.eprintln("failed to render editor: ", SDL.GetErrorString())
						return
					}
				}


				// buffer name

				buffer := editor.buffers[editor.shown_buffer]

				if SDL.RenderCopy(
					   ctx.renderer,
					   buffer.name_texture,
					   nil,
					   &buffer.name_texture_rect,
				   ) !=
				   0 {
					fmt.eprintln("failed to render editor: ", SDL.GetErrorString())
					return
				}

				{ 	// buffer
					x := editor.buffer_x
					dst_rect := SDL.Rect {
						x = x,
						y = editor.buffer_y,
					}

					{ 	// line_number_bar_border
						if SDL.SetRenderDrawColor(
							   ctx.renderer,
							   expand_values(SDL.Color{40, 40, 40, 255}),
						   ) !=
						   0 {
							fmt.eprintln("failed to set draw color: ", SDL.GetErrorString())
							return
						}
						r := SDL.Rect {
							x = editor.x + BUFFER_SPACING + editor.line_number_bar_w - 1,
							y = editor.y + TOP_BAR_HEIGHT,
							w = 1,
						}
						r.h = ctx.window_height - r.y
						if SDL.RenderDrawRect(ctx.renderer, &r) != 0 {
							fmt.eprintln("failed to render rect: ", SDL.GetErrorString())
							return
						}
					}

					for line, line_idx in buffer.lines {
						if dst_rect.y > ctx.window_height {
							break
						}

						// line number

						line_number_dst_rect := SDL.Rect {
							x = editor.x + editor.line_number_bar_w - font_code.char_width,
							y = dst_rect.y,
							h = font_code.char_height,
						}
						line_number_str := fmt.tprintf("%d", line_idx + 1)
						#reverse for lnch in line_number_str {
							r, ok := font_get_glyph_rect(&ctx, &font_code, lnch)
							if !ok {
								fmt.eprintln(
									"failed to render line number: ",
									SDL.GetErrorString(),
								)
								return
							}

							line_number_dst_rect.w = r.w
							line_number_dst_rect.h = r.h

							if SDL.SetTextureColorMod(
								   font_code.glyph_atlas,
								   ctx.editor_line_number_color.r,
								   ctx.editor_line_number_color.g,
								   ctx.editor_line_number_color.b,
							   ) !=
							   0 {
								fmt.eprintln("failed to set color mod: ", SDL.GetErrorString())
								return
							}
							if SDL.RenderCopy(
								   ctx.renderer,
								   font_code.glyph_atlas,
								   &r,
								   &line_number_dst_rect,
							   ) !=
							   0 {
								fmt.eprintln(
									"failed to render copy line number: ",
									SDL.GetErrorString(),
								)
								return
							}

							line_number_dst_rect.x -= r.w
						}

						cursor_line := line_idx == buffer.cursor_line_idx

						// line
						for ch, i in line {
							r, ok := font_get_glyph_rect(&ctx, &font_code, ch)
							if !ok {
								fmt.eprintln("failed to render character: ", SDL.GetErrorString())
								return
							}

							dst_rect.w = r.w
							dst_rect.h = r.h

							text_color := ctx.editor_text_color

							if cursor_line && i == buffer.cursor_char_idx {
								// render cursor
								r := dst_rect

								if editor.mode == .Insert {
									r.w = 2
								} else {
									text_color = ctx.editor_bg_color
								}

								if !fill_rect(ctx.renderer, &r, ctx.editor_text_color) {
									fmt.eprintln("failed to render cursor: ", SDL.GetErrorString())
									return
								}
							}

							if SDL.SetTextureColorMod(
								   font_code.glyph_atlas,
								   text_color.r,
								   text_color.g,
								   text_color.b,
							   ) !=
							   0 {
								fmt.eprintln("failed to set color mod: ", SDL.GetErrorString())
								return
							}
							if SDL.RenderCopy(
								   ctx.renderer,
								   font_code.glyph_atlas,
								   &r,
								   &dst_rect,
							   ) !=
							   0 {
								fmt.eprintln(
									"failed to render copy character: ",
									SDL.GetErrorString(),
								)
								return
							}

							dst_rect.x += r.w
						}

						if cursor_line && buffer.cursor_char_idx == len(line) {
							r := dst_rect
							r.h = font_code.char_height
							switch editor.mode {
							case .Insert:
								r.w = 2
							case .Normal:
								r.w = font_code.char_width
							}

							if !fill_rect(ctx.renderer, &r, ctx.editor_text_color) {
								fmt.eprintln(
									"failed to render cursor at empty line: ",
									SDL.GetErrorString(),
								)
								return
							}
						}

						dst_rect.x = x
						dst_rect.y += font_code.char_height
					}
				}
			}

			{ 	// bottom bar
				r := SDL.Rect {
					x = 0,
					w = ctx.window_width,
					h = font_small.char_height + 10,
				}
				r.y = ctx.window_height - r.h
				if !fill_rect(ctx.renderer, &r, ctx.file_explorer_bg_color) {
					fmt.eprintln("failed to render bottom bar: ", SDL.GetErrorString())
					return
				}

				// bottom bar border
				br := r
				br.h = 1
				if !fill_rect(ctx.renderer, &br, ctx.separator_color) {
					fmt.eprintln("failed render bottom bar border: ", SDL.GetErrorString())
					return
				}


				{ 	// show focus
					focus_str: string
					switch ctx.focus {
					case .FileExplorer:
						focus_str = "File explorer"
					case .Buffer:
						focus_str = "Buffer"
					}
					cr := SDL.Rect {
						x = r.x + SPACING * 2,
						y = r.y + r.h / 2 - font_small.char_height / 2,
					}
					if !render_line(&ctx, &font_small, focus_str, cr) {
						fmt.eprintln("failed to render focus: ", SDL.GetErrorString())
						return
					}
				}

				{ 	// show editor mode
					mode_str := fmt.tprintf("Mode: %s", editor.mode)
					cr := SDL.Rect {
						x = editor.x + BUFFER_SPACING,
						y = r.y + r.h / 2 - font_small.char_height / 2,
					}
					if !render_line(&ctx, &font_small, mode_str, cr) {
						fmt.eprintln("filed to render mode: ", SDL.GetErrorString())
						return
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
