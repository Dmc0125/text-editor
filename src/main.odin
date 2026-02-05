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

DEFAULT_WINDOW_WIDTH :: 1200
DEFAULT_WINDOW_HEIGHT :: 800

Mode :: enum {
	Normal,
	Insert,
	Visual,
}

State :: struct {
	window:                       ^SDL.Window,
	renderer:                     ^SDL.Renderer,

	// scroll
	window_width, window_height:  i32,
	viewport_x, viewport_y:       i32,
	scroll_speed:                 i32,
	last_line_y_on_screen:        i32,

	// font
	font:                         ^TTF.Font,
	font_width, font_height:      i32,
	spaces_per_tab:               i32,

	// buffer
	buffer:                       [dynamic][dynamic]rune,
	cursor_x, cursor_y:           i32,
	show_cursor:                  bool,
	mode:                         Mode,
	last_proceesed_key_timestamp: u32,
}

state_init :: proc(state: ^State, window_width, window_height: i32) -> string {
	state.window_width = window_width
	state.window_height = window_height
	state.buffer = make([dynamic][dynamic]rune, 0)
	append(&state.buffer, make([dynamic]rune, 0))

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

	return ""
}

state_fini :: proc(state: ^State) {
	SDL.DestroyRenderer(state.renderer)
	SDL.DestroyWindow(state.window)
}

state_set_screen_size :: proc(state: ^State, width, height: i32) {
	state.window_width = width
	state.window_height = height

	if state.font != nil {
		lines_per_screen_index := state.window_height / state.font_height - 1
		state.last_line_y_on_screen = state.font_height * lines_per_screen_index
	}
}

state_open_font :: proc(state: ^State, path: cstring, size: int) -> bool {
	state.font = TTF.OpenFont(path, c.int(size))
	if state.font == nil {
		return false
	}
	state.font_height = i32(TTF.FontHeight(state.font))
	state.spaces_per_tab = 2
	state.scroll_speed = state.font_height

	TTF.GlyphMetrics32(state.font, 'A', nil, nil, nil, nil, &state.font_width)
	state.font_width = i32(f32(state.font_width) * 1.25)

	lines_per_screen_index := state.window_height / state.font_height - 1
	state.last_line_y_on_screen = state.font_height * lines_per_screen_index

	return true
}

buffer_insert_rune :: proc(state: ^State, char: rune) {
	line := &state.buffer[state.cursor_y]

	if int(state.cursor_x) == len(line) {
		append(line, char)
	} else {
		inject_at(line, state.cursor_x, char)
	}
	state.cursor_x += 1
}

buffer_insert_text :: proc(state: ^State, text: string) {
	for c in text {
		if c == '\n' {
			state.cursor_x = 0
			state.cursor_y += 1
			if int(state.cursor_y) == len(state.buffer) {
				append(&state.buffer, make([dynamic]rune, 0))
			}

			state_scroll_down(state)
		} else if c == '\t' {
			for i in 0 ..< state.spaces_per_tab {
				buffer_insert_rune(state, ' ')
			}
		} else {
			buffer_insert_rune(state, c)
		}
	}
}


state_scroll_up :: proc(state: ^State) {
	line_y := state.cursor_y * state.font_height
	if line_y - state.viewport_y == 0 {
		state.viewport_y -= state.font_height
	}
}

state_scroll_down :: proc(state: ^State) {
	line_y := (state.cursor_y) * state.font_height - state.viewport_y
	if line_y == state.last_line_y_on_screen {
		state.viewport_y += state.font_height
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
			line := &state.buffer[state.cursor_y]
			rem := make([dynamic]rune)
			if int(state.cursor_x) < len(line) {
				for i := len(line) - 1; i >= int(state.cursor_x); i -= 1 {
					append(&rem, line[i])
					pop(line)
				}
			}

			state_scroll_down(state)

			state.cursor_x = 0
			state.cursor_y += 1

			if int(state.cursor_y) == len(state.buffer) {
				append(&state.buffer, rem)
			} else {
				inject_at(&state.buffer, state.cursor_y, rem)
			}

			render = true
		case .BACKSPACE:
			line := &state.buffer[state.cursor_y]

			if state.cursor_y == 0 {
				if len(line) > 0 && state.cursor_x > 0 {
					ordered_remove(line, state.cursor_x - 1)
					state.cursor_x -= 1
					render = true
				}
			} else {
				if state.cursor_x == 0 {
					state_scroll_up(state)

					if len(line) == 0 {
						// delete line
						ordered_remove(&state.buffer, state.cursor_y)
						state.cursor_y -= 1
						state.cursor_x = i32(len(state.buffer[state.cursor_y]))
					} else {
						// merge with previous line
						prev_line := &state.buffer[state.cursor_y - 1]
						ordered_remove(&state.buffer, state.cursor_y)
						state.cursor_x = i32(len(prev_line))
						state.cursor_y -= 1
						append(prev_line, ..line[:])
					}
					render = true
				} else if len(line) > 0 {
					// delete char
					ordered_remove(line, state.cursor_x - 1)
					state.cursor_x -= 1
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
			if state.cursor_x == 0 && state.cursor_y > 0 {
				state_scroll_up(state)

				state.cursor_y -= 1
				prev_line := &state.buffer[state.cursor_y]
				state.cursor_x = i32(len(prev_line))
				render = true
			} else if state.cursor_x > 0 {
				state.cursor_x -= 1
				render = true
			}
		case .j:
			// down
			if int(state.cursor_y) < len(state.buffer) - 1 {
				state_scroll_down(state)

				state.cursor_y += 1
				next_line := &state.buffer[state.cursor_y]
				state.cursor_x = min(i32(len(next_line)), state.cursor_x)
				render = true
			}
		case .k:
			// up
			if state.cursor_y > 0 {
				state_scroll_up(state)

				state.cursor_y -= 1
				prev_line := &state.buffer[state.cursor_y]
				state.cursor_x = min(i32(len(prev_line)), state.cursor_x)
				render = true
			}
		case .l:
			// right
			if len(state.buffer) > 0 {
				line := &state.buffer[state.cursor_y]

				if int(state.cursor_x) == len(line) &&
				   int(state.cursor_y) < len(state.buffer) - 1 {
					state_scroll_down(state)

					state.cursor_x = 0
					state.cursor_y += 1
					render = true
				} else if len(line) > 0 && int(state.cursor_x) < len(line) {
					state.cursor_x += 1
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

render_text :: proc(state: ^State, text: []rune, x, y: i32, color: SDL.Color) -> bool {
	rect := SDL.Rect {
		x = x,
		y = i32(y) * state.font_height - state.viewport_y,
		h = state.font_height,
	}
	if rect.y + rect.h < 0 || rect.x > state.window_width || rect.y > state.window_height {
		return true
	}

	line_str := utf8.runes_to_string(text)
	line_cstr := strings.clone_to_cstring(line_str)
	surface := TTF.RenderUTF8_Blended(state.font, line_cstr, color)
	if surface == nil {
		return false
	}
	defer SDL.FreeSurface(surface)
	rect.w = surface.w

	texture := SDL.CreateTextureFromSurface(state.renderer, surface)
	if texture == nil {
		return false
	}
	defer SDL.DestroyTexture(texture)

	SDL.RenderCopy(state.renderer, texture, nil, &rect)

	return true
}

main :: proc() {
	state := State{}
	if err := state_init(&state, DEFAULT_WINDOW_WIDTH, DEFAULT_WINDOW_HEIGHT); len(err) > 0 {
		fmt.println(err)
		return
	}
	defer state_fini(&state)

	if !state_open_font(&state, "fonts/JetBrainsMono-Regular.ttf", 16) {
		err := SDL.GetErrorString()
		fmt.eprintln("failed to open font: ", err)
		return
	}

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
					render = true
				}
			case .KEYDOWN:
				render = state_handle_keydown(&state, event.key)
			case .WINDOWEVENT:
				if event.window.event == .SIZE_CHANGED {
					state_set_screen_size(&state, event.window.data1, event.window.data2)
					render = true
				}
			case .MOUSEWHEEL:
				switch {
				case event.wheel.y > 0:
					// up
					if state.viewport_y > 0 {
						state.viewport_y -= state.scroll_speed
						render = true
					}
				case event.wheel.y < 0:
					// down
					max_height := i32(len(state.buffer)) * state.font_height
					lines_per_screen := state.window_height / state.font_height

					can_scroll_down :=
						state.viewport_y < max_height - state.window_height / 2 &&
						i32(len(state.buffer)) > lines_per_screen

					if can_scroll_down {
						state.viewport_y += state.scroll_speed
						render = true
					}
				}
			case .QUIT:
				break loop
			}

			state.show_cursor = true
		} else {
			state.show_cursor = !state.show_cursor
			render = true
		}


		// render

		if render {
			// clear
			SDL.SetRenderDrawColor(state.renderer, 0, 0, 0, 255)
			SDL.RenderClear(state.renderer)

			// render buffer
			line_number_w := i32(state.font_width * 6)
			buffer_x := line_number_w + state.font_width

			SDL.SetRenderDrawColor(state.renderer, 50, 50, 50, 255)
			SDL.RenderDrawLine(
				state.renderer,
				line_number_w,
				0,
				line_number_w,
				state.window_height,
			)

			for line, y in state.buffer {
				// render line number
				line_number := fmt.tprint(i32(y + 1))
				line_number_x :=
					line_number_w - state.font_width * i32(len(line_number)) - state.font_width

				if !render_text(
					&state,
					utf8.string_to_runes(line_number),
					line_number_x,
					i32(y),
					SDL.Color{150, 150, 150, 255},
				) {
					fmt.eprintln("failed to render line number: ", SDL.GetErrorString())
					return
				}

				if len(line) == 0 {
					continue
				}

				// render line

				if !render_text(&state, line[:], buffer_x, i32(y), SDL.Color{255, 255, 255, 255}) {
					fmt.eprintln("failed to render line: ", SDL.GetErrorString())
					return
				}
			}

			// render cursor

			if state.show_cursor {
				x, y, h: i32 = buffer_x, state.font_height * state.cursor_y, state.font_height

				// get x offset and height of cursor
				if int(state.cursor_y) < len(state.buffer) {
					line := state.buffer[state.cursor_y]
					if len(line) > 0 {
						for i in 0 ..< state.cursor_x {
							advance: i32
							if TTF.GlyphMetrics32(
								   state.font,
								   line[i],
								   nil,
								   nil,
								   nil,
								   nil,
								   &advance,
							   ) !=
							   0 {
								err := SDL.GetErrorString()
								fmt.eprintln("failed to get glyph metrics: ", err)
								return
							}
							x += advance
						}
					}
				}
				dst := SDL.Rect{x, y - state.viewport_y, 2, h}
				SDL.SetRenderDrawColor(state.renderer, 255, 255, 255, 255)
				if SDL.RenderFillRect(state.renderer, &dst) != 0 {
					err := SDL.GetErrorString()
					fmt.eprintln("failed to render cursor: ", err)
					return
				}

			}

			// render
			SDL.RenderPresent(state.renderer)
		}

		render = false
	}
}
