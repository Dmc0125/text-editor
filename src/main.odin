package main

import "base:runtime"
import "core:c"
import "core:container/intrusive/list"
import "core:fmt"
import "core:os"
import "core:path/slashpath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:text/regex"
import "core:time"
import "core:unicode/utf8"

import SDL "vendor:sdl2"
import TTF "vendor:sdl2/ttf"

DEFAULT_WINDOW_WIDTH :: 1280
DEFAULT_WINDOW_HEIGHT :: 800

// Mode :: enum {
// 	Normal,
// 	Insert,
// 	Visual,
// }
//
// State :: struct {
// 	window_width, window_height:  i32,
// 	window:                       ^SDL.Window,
// 	renderer:                     ^SDL.Renderer,
//
// 	// buffer
// 	buffer:                       [dynamic][dynamic]rune,
// 	cursor_char, cursor_line:     i32,
// 	mode:                         Mode,
// 	last_proceesed_key_timestamp: u32,
// 	spaces_per_tab:               i32,
//
// 	// ui
// 	font_small:                   Font,
// 	font_code:                    Font,
// 	editor_panel:                 EditorPanel,
// 	bottom_bar:                   BottomBar,
// }
//
// state_init :: proc(state: ^State, window_width, window_height: i32) -> string {
// 	state.window_width = window_width
// 	state.window_height = window_height
//
// 	if SDL.Init(SDL.INIT_VIDEO) != 0 {
// 		fmt.eprintln("failed to init SDL")
// 	}
//
// 	state.window = SDL.CreateWindow(
// 		"Text editor",
// 		SDL.WINDOWPOS_CENTERED,
// 		SDL.WINDOWPOS_CENTERED,
// 		window_width,
// 		window_height,
// 		{.RESIZABLE},
// 	)
// 	if state.window == nil {
// 		return "failed to create window"
// 	}
//
// 	state.renderer = SDL.CreateRenderer(state.window, -1, {})
// 	if state.renderer == nil {
// 		return "failed to create renderer"
// 	}
// 	if TTF.Init() != 0 {
// 		return "failed to init ttf"
// 	}
//
// 	state.buffer = make([dynamic][dynamic]rune, 0)
// 	append(&state.buffer, make([dynamic]rune, 0))
//
// 	return ""
// }
//
// buffer_insert_rune :: proc(state: ^State, char: rune) {
// 	line := &state.buffer[state.cursor_line]
//
// 	if int(state.cursor_char) == len(line) {
// 		append(line, char)
// 	} else {
// 		inject_at(line, state.cursor_char, char)
// 	}
// 	state.cursor_char += 1
// }
//
// buffer_insert_text :: proc(state: ^State, text: string) {
// 	for c in text {
// 		if c == '\n' {
// 			state.cursor_char = 0
// 			state.cursor_line += 1
// 			if int(state.cursor_line) == len(state.buffer) {
// 				append(&state.buffer, make([dynamic]rune, 0))
// 			}
//
// 			editor_panel_scroll_down(&state.editor_panel, state)
// 		} else if c == '\t' {
// 			for i in 0 ..< state.spaces_per_tab {
// 				buffer_insert_rune(state, ' ')
// 			}
// 		} else {
// 			buffer_insert_rune(state, c)
// 		}
// 	}
// }

// state_handle_keydown :: proc(state: ^State, event: SDL.KeyboardEvent) -> (render: bool) {
// 	switch state.mode {
// 	case .Insert:
// 		#partial switch event.keysym.sym {
// 		case .ESCAPE:
// 			state.mode = .Normal
// 			render = true
// 		case .TAB:
// 			for i in 0 ..< state.spaces_per_tab {
// 				buffer_insert_rune(state, ' ')
// 			}
// 			render = true
// 		case .RETURN:
// 			line := &state.buffer[state.cursor_line]
// 			rem := make([dynamic]rune)
// 			if int(state.cursor_char) < len(line) {
// 				for i := len(line) - 1; i >= int(state.cursor_char); i -= 1 {
// 					append(&rem, line[i])
// 					pop(line)
// 				}
// 			}
//
// 			editor_panel_scroll_down(&state.editor_panel, state)
//
// 			state.cursor_char = 0
// 			state.cursor_line += 1
//
// 			if int(state.cursor_line) == len(state.buffer) {
// 				append(&state.buffer, rem)
// 			} else {
// 				inject_at(&state.buffer, state.cursor_line, rem)
// 			}
//
// 			render = true
// 		case .BACKSPACE:
// 			line := &state.buffer[state.cursor_line]
//
// 			if state.cursor_line == 0 {
// 				if len(line) > 0 && state.cursor_char > 0 {
// 					ordered_remove(line, state.cursor_char - 1)
// 					state.cursor_char -= 1
// 					render = true
// 				}
// 			} else {
// 				if state.cursor_char == 0 {
// 					editor_panel_scroll_up(&state.editor_panel, state)
//
// 					if len(line) == 0 {
// 						// delete line
// 						ordered_remove(&state.buffer, state.cursor_line)
// 						state.cursor_line -= 1
// 						state.cursor_char = i32(len(state.buffer[state.cursor_line]))
// 					} else {
// 						// merge with previous line
// 						prev_line := &state.buffer[state.cursor_line - 1]
// 						ordered_remove(&state.buffer, state.cursor_line)
// 						state.cursor_char = i32(len(prev_line))
// 						state.cursor_line -= 1
// 						append(prev_line, ..line[:])
// 					}
// 					render = true
// 				} else if len(line) > 0 {
// 					// delete char
// 					ordered_remove(line, state.cursor_char - 1)
// 					state.cursor_char -= 1
// 					render = true
// 				}
// 			}
// 		}
// 	case .Normal:
// 		#partial switch event.keysym.sym {
// 		case .i:
// 			state.mode = .Insert
// 			render = true
// 		case .h:
// 			// left
// 			if state.cursor_char == 0 && state.cursor_line > 0 {
// 				editor_panel_scroll_up(&state.editor_panel, state)
//
// 				state.cursor_line -= 1
// 				prev_line := &state.buffer[state.cursor_line]
// 				state.cursor_char = i32(len(prev_line))
// 				render = true
// 			} else if state.cursor_char > 0 {
// 				state.cursor_char -= 1
// 				editor_panel_scroll_left(&state.editor_panel, state)
// 				render = true
// 			}
// 		case .j:
// 			// down
// 			if int(state.cursor_line) < len(state.buffer) - 1 {
// 				editor_panel_scroll_down(&state.editor_panel, state)
//
// 				state.cursor_line += 1
// 				next_line := &state.buffer[state.cursor_line]
// 				state.cursor_char = min(i32(len(next_line)), state.cursor_char)
// 				render = true
// 			}
// 		case .k:
// 			// up
// 			if state.cursor_line > 0 {
// 				editor_panel_scroll_up(&state.editor_panel, state)
//
// 				state.cursor_line -= 1
// 				prev_line := &state.buffer[state.cursor_line]
// 				state.cursor_char = min(i32(len(prev_line)), state.cursor_char)
// 				render = true
// 			}
// 		case .l:
// 			// right
// 			if len(state.buffer) > 0 {
// 				line := &state.buffer[state.cursor_line]
//
// 				if int(state.cursor_char) == len(line) &&
// 				   int(state.cursor_line) < len(state.buffer) - 1 {
// 					editor_panel_scroll_down(&state.editor_panel, state)
// 					state.editor_panel.scroll_x = 0
//
// 					state.cursor_char = 0
// 					state.cursor_line += 1
// 					render = true
// 				} else if len(line) > 0 && int(state.cursor_char) < len(line) {
// 					state.cursor_char += 1
// 					editor_panel_scroll_right(&state.editor_panel, state)
// 					render = true
// 				}
// 			}
// 		}
// 	case .Visual:
// 	}
//
// 	#partial switch state.mode {
// 	case .Insert, .Normal:
// 		if event.keysym.sym == .v && .LCTRL in event.keysym.mod {
// 			if SDL.HasClipboardText() {
// 				text := SDL.GetClipboardText()
// 				buffer_insert_text(state, string(text))
// 				render = true
// 			}
// 		}
// 	}
//
// 	if render {
// 		state.last_proceesed_key_timestamp = event.timestamp
// 	}
//
// 	return
// }

render_text :: proc(
	renderer: ^SDL.Renderer,
	font: ^Font,
	rect: SDL.Rect,
	text: string,
	color: SDL.Color,
	allocator: runtime.Allocator = context.temp_allocator,
) -> bool {
	r := rect
	r.h = font.char_height

	surface := TTF.RenderUTF8_Blended(font.font, strings.clone_to_cstring(text), color)
	if surface == nil {
		return false
	}
	defer SDL.FreeSurface(surface)
	r.w = surface.w

	texture := SDL.CreateTextureFromSurface(renderer, surface)
	if texture == nil {
		return false
	}
	defer SDL.DestroyTexture(texture)

	SDL.RenderCopy(renderer, texture, nil, &r)
	return true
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
	is_shown:    bool,
	parent_path: string,
	name:        string,
	path:        string,
	data:        union {
		File,
		Directory,
	},

	// ui
	using rect:  SDL.Rect,
	hover_rect:  SDL.Rect,
}

FileExplorer :: struct {
	// ui
	font:                        ^Font,
	shown:                       bool,
	using rect:                  SDL.Rect,
	spacing_x, spacing_y:        i32,

	// project name
	project_name:                string,
	project_name_text_rect:      SDL.Rect,
	project_name_separator_rect: SDL.Rect,

	// nodes
	nodes:                       [dynamic]FileExplorerNode,
	node_line_idx:               int,
	shown_nodes_count:           int,
}

file_explorer_init :: proc(fe: ^FileExplorer) -> string {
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

	entries, err := load_dir_entries(cwd)
	if err != "" {
		return err
	}

	fe.shown_nodes_count = len(entries)

	entry_to_node :: proc(entry: os.File_Info, dir: string, is_shown: bool) -> FileExplorerNode {
		if entry.is_dir {
			return FileExplorerNode {
				is_shown = is_shown,
				parent_path = dir,
				name = entry.name,
				path = entry.fullpath,
				data = Directory{},
			}
		} else {
			return FileExplorerNode {
				is_shown = is_shown,
				parent_path = dir,
				name = entry.name,
				path = entry.fullpath,
				data = File{},
			}
		}
	}

	stack := make([dynamic]FileExplorerNode, allocator = context.temp_allocator)
	#reverse for entry in entries {
		append(&stack, entry_to_node(entry, "", true))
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
				append(&stack, entry_to_node(entry, n.path, false))
			}
		}
	}

	return ""
}

file_explorer_layout :: proc(fe: ^FileExplorer) {
	if !fe.shown {
		return
	}

	y := fe.y + fe.spacing_y

	// project name
	fe.project_name_text_rect = SDL.Rect {
		x = fe.x + fe.spacing_x,
		y = y,
		h = fe.font.char_height,
	}
	y += fe.font.char_height + fe.spacing_y

	// project name separator
	sep_r := SDL.Rect{fe.x, y, fe.w, 1}
	fe.project_name_separator_rect = sep_r
	y += sep_r.h + fe.spacing_y

	// nodes

	// each node has spacing / 2 padding on top and bottom
	node_padding := fe.spacing_y / 2

	for &node in &fe.nodes {
		if !node.is_shown {
			continue
		}
		node.hover_rect = {fe.x, y, fe.w, fe.font.char_height + fe.spacing_y}
		fmt.println(node.hover_rect)
		node.rect = {
			x = fe.x + fe.spacing_x,
			y = y + node_padding,
			h = fe.font.char_height,
		}
		node.rect.w = fe.w - node.rect.x

		y += fe.font.char_height + fe.spacing_y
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

file_explorer_handle_keydown :: proc(fe: ^FileExplorer, event: SDL.KeyboardEvent) -> bool {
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
			file_explorer_layout(fe)
		} else {
			// load buffer
			// file := fe.nodes[focused_i]

			// os.read_entire_file_from_filename_or_err()
		}

		return true
	}

	return false
}

Focus :: enum {
	FileExplorer,
}

main :: proc() {
	// init

	if SDL.Init(SDL.INIT_VIDEO) != 0 {
		fmt.eprintln("failed to init SDL: ", SDL.GetErrorString())
		return
	}

	window_width, window_height: i32 = DEFAULT_WINDOW_WIDTH, DEFAULT_WINDOW_HEIGHT
	window := SDL.CreateWindow(
		"Text editor",
		SDL.WINDOWPOS_CENTERED,
		SDL.WINDOWPOS_CENTERED,
		window_width,
		window_height,
		{.RESIZABLE},
	)
	if window == nil {
		fmt.eprintln("failed to create window: ", SDL.GetErrorString())
		return
	}

	renderer := SDL.CreateRenderer(window, -1, {})
	if renderer == nil {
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

	// state

	file_explorer := FileExplorer {
		font = &font_small,
		shown = true,
		rect = SDL.Rect{w = 200, h = window_height},
		spacing_x = 10,
		spacing_y = 5,
	}
	if err := file_explorer_init(&file_explorer); err != "" {
		fmt.eprintln(err)
		return
	}
	file_explorer_layout(&file_explorer)
	mouse_hover_node_path: string

	// editor

	Buffer :: [dynamic][dynamic]rune
	buffers := make(map[string]Buffer)

	focus := Focus.FileExplorer


	// loop

	render := true
	loop: for {
		// input

		event: SDL.Event
		if !render && SDL.WaitEventTimeout(&event, 500) {
			#partial switch event.type {
			case .TEXTINPUT:
			// if state.mode == .Insert &&
			//    event.text.timestamp != state.last_proceesed_key_timestamp {
			// 	char, r := utf8.decode_rune_in_bytes(event.text.text[:])
			// 	if r == utf8.RUNE_ERROR {
			// 		fmt.println("invalid utf8 char: ", string(event.text.text[:]))
			// 		return
			// 	}
			//
			// 	buffer_insert_rune(&state, char)
			// 	editor_panel_scroll_right(&state.editor_panel, &state)
			// 	render = true
			// }
			case .KEYDOWN:
				if focus == .FileExplorer {
					render = file_explorer_handle_keydown(&file_explorer, event.key)
				}
			case .MOUSEBUTTONDOWN:
				if mouse_hover_node_path != "" {
					for n, i in file_explorer.nodes {
						if n.path != mouse_hover_node_path || !n.is_shown {
							continue
						}
						switch _ in n.data {
						case Directory:
							file_explorer_toggle_node_children(
								&file_explorer,
								i,
								mouse_hover_node_path,
							)
							file_explorer_layout(&file_explorer)
						case File:
						}
						render = true
						break
					}
				}
			case .MOUSEMOTION:
				render = mouse_hover_node_path != ""
				mouse_hover_node_path = ""

				x, y := event.motion.x, event.motion.y
				fe_max_x, fe_max_y :=
					file_explorer.x + file_explorer.w, file_explorer.y + file_explorer.h
				if x > file_explorer.x && x < fe_max_x && y > file_explorer.y && y < fe_max_y {
					// inside file explorer

					if len(file_explorer.nodes) > 0 {
						for &n in &file_explorer.nodes {
							if !n.is_shown {
								continue
							}
							if y > n.hover_rect.y && y < n.hover_rect.y + n.hover_rect.h {
								mouse_hover_node_path = n.path
								render = true
								break
							}
						}
					}
				}
			case .WINDOWEVENT:
				if event.window.event == .SIZE_CHANGED {
					window_width = event.window.data1
					window_height = event.window.data2

					// bottom_bar_layout(&state.bottom_bar, &state)
					// editor_panel_layout(&state.editor_panel, &state)

					render = true
				}
			case .MOUSEWHEEL:
			// switch {
			// case event.wheel.y > 0:
			// 	// up
			// 	if state.editor_panel.scroll_y > 0 {
			// 		state.editor_panel.scroll_y -= state.editor_panel.scroll_speed
			//
			// 		top_line_idx := state.editor_panel.scroll_y / state.font_code.char_height
			// 		bottom_line_idx := top_line_idx + (state.editor_panel.lines_per_screen - 1)
			//
			// 		if state.cursor_line > bottom_line_idx {
			// 			state.cursor_line = bottom_line_idx
			// 		}
			//
			// 		render = true
			// 	}
			// case event.wheel.y < 0:
			// 	// down
			// 	max_height := i32(len(state.buffer)) * state.font_code.char_height
			// 	can_scroll_down :=
			// 		state.editor_panel.scroll_y < max_height - state.editor_panel.rect.h / 2 &&
			// 		i32(len(state.buffer)) > state.editor_panel.lines_per_screen
			//
			// 	if can_scroll_down {
			// 		state.editor_panel.scroll_y += state.editor_panel.scroll_speed
			//
			// 		top_line_idx := state.editor_panel.scroll_y / state.font_code.char_height
			// 		if state.cursor_line < top_line_idx {
			// 			state.cursor_line = top_line_idx
			// 		}
			//
			// 		render = true
			// 	}
			// case event.wheel.x > 0:
			// // left
			// case event.wheel.x < 0:
			// // right
			// }
			case .QUIT:
				break loop
			}

			// state.editor_panel.show_cursor = true
		} else {
			// state.editor_panel.show_cursor = !state.editor_panel.show_cursor
			render = true
		}

		// render

		if render {
			// clear screen
			SDL.SetRenderDrawColor(renderer, 0, 0, 0, 255)
			if SDL.RenderClear(renderer) != 0 {
				fmt.eprintln("failed to clear screen: ", SDL.GetErrorString())
				return
			}

			separator_color := SDL.Color{80, 80, 80, 255}
			bg_color := SDL.Color{30, 30, 30, 255}
			text_color := SDL.Color{255, 255, 255, 255}

			if file_explorer.shown {
				// render file explorer

				// render sidebar
				SDL.SetRenderDrawColor(renderer, expand_values(bg_color))
				if SDL.RenderFillRect(renderer, &file_explorer.rect) != 0 {
					fmt.eprintln("failed to render file explorer: ", SDL.GetErrorString())
					return
				}

				{ 	// render right border
					x, y, w, h := expand_values(file_explorer.rect)
					SDL.SetRenderDrawColor(renderer, expand_values(separator_color))
					if SDL.RenderDrawLine(renderer, x + w, y, x + w + 1, y + h) != 0 {
						fmt.eprintln("failed to render file explorer: ", SDL.GetErrorString())
						return
					}
				}

				// render project name
				if !render_text(
					renderer,
					&font_small,
					file_explorer.project_name_text_rect,
					file_explorer.project_name,
					text_color,
				) {
					fmt.eprintln("failed to render file explorer: ", SDL.GetErrorString())
					return
				}

				{ 	// render file name separator
					x, y, w, h := expand_values(file_explorer.project_name_separator_rect)
					SDL.SetRenderDrawColor(renderer, expand_values(separator_color))
					if SDL.RenderDrawLine(renderer, x, y, x + w, y) != 0 {
						fmt.eprintln(
							"failed to render file name separator: ",
							SDL.GetErrorString(),
						)
						return
					}
				}

				node_idx := 0
				for n in file_explorer.nodes {
					if !n.is_shown {
						continue
					}

					if n.path == mouse_hover_node_path {
						SDL.SetRenderDrawColor(renderer, 80, 80, 80, 255)
						r := n.hover_rect
						if SDL.RenderFillRect(renderer, &r) != 0 {
							fmt.eprintln("failed to render file explorer: ", SDL.GetErrorString())
							return
						}
					} else if node_idx == file_explorer.node_line_idx {
						SDL.SetRenderDrawColor(renderer, 50, 50, 50, 255)
						r := n.hover_rect
						if SDL.RenderFillRect(renderer, &r) != 0 {
							fmt.eprintln("failed to render file explorer: ", SDL.GetErrorString())
							return
						}
					}

					node_idx += 1

					name := n.name
					color: SDL.Color
					switch f in n.data {
					case File:
						color = text_color
					case Directory:
						color = SDL.Color{150, 150, 255, 255}
					}

					if !render_text(renderer, &font_small, n.rect, name, color) {
						fmt.eprintln("failed to render file explorer: ", SDL.GetErrorString())
						return
					}
				}
			}

			// render editor
			// render

			render = false
			SDL.RenderPresent(renderer)

			free_all(context.temp_allocator)
		}
	}
}
