package main

import "core:c"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:text/regex"
import "core:time"
import "core:unicode/utf8"

import SDL "vendor:sdl2"
import TTF "vendor:sdl2/ttf"

DEFAULT_WINDOW_WIDTH :: 1280
DEFAULT_WINDOW_HEIGHT :: 800

Mode :: enum {
	Normal,
	Insert,
	Visual,
}

State :: struct {
	window_width, window_height:  i32,
	window:                       ^SDL.Window,
	renderer:                     ^SDL.Renderer,

	// buffer
	buffer:                       [dynamic][dynamic]rune,
	cursor_char, cursor_line:     i32,
	mode:                         Mode,
	last_proceesed_key_timestamp: u32,
	spaces_per_tab:               i32,

	// ui
	font_small:                   Font,
	font_code:                    Font,
	editor_panel:                 EditorPanel,
	bottom_bar:                   BottomBar,
}

state_init :: proc(state: ^State, window_width, window_height: i32) -> string {
	state.window_width = window_width
	state.window_height = window_height

	if SDL.Init(SDL.INIT_VIDEO) != 0 {
		fmt.eprintln("failed to init SDL")
	}

	state.window = SDL.CreateWindow(
		"Text editor",
		SDL.WINDOWPOS_CENTERED,
		SDL.WINDOWPOS_CENTERED,
		window_width,
		window_height,
		{.RESIZABLE},
	)
	if state.window == nil {
		return "failed to create window"
	}

	state.renderer = SDL.CreateRenderer(state.window, -1, {})
	if state.renderer == nil {
		return "failed to create renderer"
	}
	if TTF.Init() != 0 {
		return "failed to init ttf"
	}

	state.buffer = make([dynamic][dynamic]rune, 0)
	append(&state.buffer, make([dynamic]rune, 0))

	return ""
}

buffer_insert_rune :: proc(state: ^State, char: rune) {
	line := &state.buffer[state.cursor_line]

	if int(state.cursor_char) == len(line) {
		append(line, char)
	} else {
		inject_at(line, state.cursor_char, char)
	}
	state.cursor_char += 1
}

buffer_insert_text :: proc(state: ^State, text: string) {
	for c in text {
		if c == '\n' {
			state.cursor_char = 0
			state.cursor_line += 1
			if int(state.cursor_line) == len(state.buffer) {
				append(&state.buffer, make([dynamic]rune, 0))
			}

			editor_panel_scroll_down(&state.editor_panel, state)
		} else if c == '\t' {
			for i in 0 ..< state.spaces_per_tab {
				buffer_insert_rune(state, ' ')
			}
		} else {
			buffer_insert_rune(state, c)
		}
	}
}


state_handle_keydown :: proc(state: ^State, event: SDL.KeyboardEvent) -> (render: bool) {
	switch state.mode {
	case .Insert:
		#partial switch event.keysym.sym {
		case .ESCAPE:
			state.mode = .Normal
			render = true
		case .TAB:
			for i in 0 ..< state.spaces_per_tab {
				buffer_insert_rune(state, ' ')
			}
			render = true
		case .RETURN:
			line := &state.buffer[state.cursor_line]
			rem := make([dynamic]rune)
			if int(state.cursor_char) < len(line) {
				for i := len(line) - 1; i >= int(state.cursor_char); i -= 1 {
					append(&rem, line[i])
					pop(line)
				}
			}

			editor_panel_scroll_down(&state.editor_panel, state)

			state.cursor_char = 0
			state.cursor_line += 1

			if int(state.cursor_line) == len(state.buffer) {
				append(&state.buffer, rem)
			} else {
				inject_at(&state.buffer, state.cursor_line, rem)
			}

			render = true
		case .BACKSPACE:
			line := &state.buffer[state.cursor_line]

			if state.cursor_line == 0 {
				if len(line) > 0 && state.cursor_char > 0 {
					ordered_remove(line, state.cursor_char - 1)
					state.cursor_char -= 1
					render = true
				}
			} else {
				if state.cursor_char == 0 {
					editor_panel_scroll_up(&state.editor_panel, state)

					if len(line) == 0 {
						// delete line
						ordered_remove(&state.buffer, state.cursor_line)
						state.cursor_line -= 1
						state.cursor_char = i32(len(state.buffer[state.cursor_line]))
					} else {
						// merge with previous line
						prev_line := &state.buffer[state.cursor_line - 1]
						ordered_remove(&state.buffer, state.cursor_line)
						state.cursor_char = i32(len(prev_line))
						state.cursor_line -= 1
						append(prev_line, ..line[:])
					}
					render = true
				} else if len(line) > 0 {
					// delete char
					ordered_remove(line, state.cursor_char - 1)
					state.cursor_char -= 1
					render = true
				}
			}
		}
	case .Normal:
		#partial switch event.keysym.sym {
		case .i:
			state.mode = .Insert
			render = true
		case .h:
			// left
			if state.cursor_char == 0 && state.cursor_line > 0 {
				editor_panel_scroll_up(&state.editor_panel, state)

				state.cursor_line -= 1
				prev_line := &state.buffer[state.cursor_line]
				state.cursor_char = i32(len(prev_line))
				render = true
			} else if state.cursor_char > 0 {
				state.cursor_char -= 1
				editor_panel_scroll_left(&state.editor_panel, state)
				render = true
			}
		case .j:
			// down
			if int(state.cursor_line) < len(state.buffer) - 1 {
				editor_panel_scroll_down(&state.editor_panel, state)

				state.cursor_line += 1
				next_line := &state.buffer[state.cursor_line]
				state.cursor_char = min(i32(len(next_line)), state.cursor_char)
				render = true
			}
		case .k:
			// up
			if state.cursor_line > 0 {
				editor_panel_scroll_up(&state.editor_panel, state)

				state.cursor_line -= 1
				prev_line := &state.buffer[state.cursor_line]
				state.cursor_char = min(i32(len(prev_line)), state.cursor_char)
				render = true
			}
		case .l:
			// right
			if len(state.buffer) > 0 {
				line := &state.buffer[state.cursor_line]

				if int(state.cursor_char) == len(line) &&
				   int(state.cursor_line) < len(state.buffer) - 1 {
					editor_panel_scroll_down(&state.editor_panel, state)
					state.editor_panel.scroll_x = 0

					state.cursor_char = 0
					state.cursor_line += 1
					render = true
				} else if len(line) > 0 && int(state.cursor_char) < len(line) {
					state.cursor_char += 1
					editor_panel_scroll_right(&state.editor_panel, state)
					render = true
				}
			}
		}
	case .Visual:
	}

	#partial switch state.mode {
	case .Insert, .Normal:
		if event.keysym.sym == .v && .LCTRL in event.keysym.mod {
			if SDL.HasClipboardText() {
				text := SDL.GetClipboardText()
				buffer_insert_text(state, string(text))
				render = true
			}
		}
	}

	if render {
		state.last_proceesed_key_timestamp = event.timestamp
	}

	return
}


main :: proc() {
	state := State{}
	if err := state_init(&state, DEFAULT_WINDOW_WIDTH, DEFAULT_WINDOW_HEIGHT); len(err) > 0 {
		fmt.println(err)
		return
	}

	FONT_DEFAULT :: "fonts/JetBrainsMono-Regular.ttf"

	if !font_load(&state.font_small, FONT_DEFAULT, 14) {
		fmt.eprintln("failed to load font_small: ", SDL.GetErrorString())
		return
	}
	if !font_load(&state.font_code, FONT_DEFAULT, 16) {
		fmt.eprintln("failed to load font_code: ", SDL.GetErrorString())
		return
	}

	bottom_bar_init(&state.bottom_bar, &state)
	editor_panel_init(&state.editor_panel, &state)

	render := true
	loop: for {
		// input

		event: SDL.Event
		if SDL.WaitEventTimeout(&event, 500) {
			#partial switch event.type {
			case .TEXTINPUT:
				if state.mode == .Insert &&
				   event.text.timestamp != state.last_proceesed_key_timestamp {
					char, r := utf8.decode_rune_in_bytes(event.text.text[:])
					if r == utf8.RUNE_ERROR {
						fmt.println("invalid utf8 char: ", string(event.text.text[:]))
						return
					}

					buffer_insert_rune(&state, char)
					editor_panel_scroll_right(&state.editor_panel, &state)
					render = true
				}
			case .KEYDOWN:
				render = state_handle_keydown(&state, event.key)
			case .WINDOWEVENT:
				if event.window.event == .SIZE_CHANGED {
					state.window_width = event.window.data1
					state.window_height = event.window.data2

					bottom_bar_layout(&state.bottom_bar, &state)
					editor_panel_layout(&state.editor_panel, &state)

					render = true
				}
			case .MOUSEWHEEL:
				switch {
				case event.wheel.y > 0:
					// up
					if state.editor_panel.scroll_y > 0 {
						state.editor_panel.scroll_y -= state.editor_panel.scroll_speed

						top_line_idx := state.editor_panel.scroll_y / state.font_code.char_height
						bottom_line_idx := top_line_idx + (state.editor_panel.lines_per_screen - 1)

						if state.cursor_line > bottom_line_idx {
							state.cursor_line = bottom_line_idx
						}

						render = true
					}
				case event.wheel.y < 0:
					// down
					max_height := i32(len(state.buffer)) * state.font_code.char_height
					can_scroll_down :=
						state.editor_panel.scroll_y < max_height - state.editor_panel.rect.h / 2 &&
						i32(len(state.buffer)) > state.editor_panel.lines_per_screen

					if can_scroll_down {
						state.editor_panel.scroll_y += state.editor_panel.scroll_speed

						top_line_idx := state.editor_panel.scroll_y / state.font_code.char_height
						if state.cursor_line < top_line_idx {
							state.cursor_line = top_line_idx
						}

						render = true
					}
				case event.wheel.x > 0:
				// left
				case event.wheel.x < 0:
				// right
				}


			case .QUIT:
				break loop
			}

			state.editor_panel.show_cursor = true
		} else {
			state.editor_panel.show_cursor = !state.editor_panel.show_cursor
			render = true
		}

		// render

		if render {
			// // clear
			// SDL.SetRenderDrawColor(state.renderer, 0, 0, 0, 255)
			// SDL.RenderClear(state.renderer)

			if !editor_panel_render(&state.editor_panel, &state) {
				fmt.eprintln("failed to render editor panel: ", SDL.GetErrorString())
				return
			}

			if !bottom_bar_render(&state.bottom_bar, &state) {
				fmt.eprintln("failed to render bottom bar: ", SDL.GetErrorString())
				return
			}

			// render
			SDL.RenderPresent(state.renderer)

			free_all(context.temp_allocator)
		}

		render = false
	}
}
