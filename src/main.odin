package main

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:text/regex"
import "core:time"
import "core:unicode/utf8"

import SDL "vendor:sdl2"
import TTF "vendor:sdl2/ttf"

DEFAULT_WINDOW_WIDTH :: 1200
DEFAULT_WINDOW_HEIGHT :: 800

State :: struct {
	window_width, window_height: i32,
	viewport_x, viewport_y:      i32,
	font:                        ^TTF.Font,
	font_height:                 i32,
	buffer:                      [dynamic][dynamic]rune,
	cursor_x, cursor_y:          i32,
}

state_init :: proc(state: ^State, window_width, window_height: i32) {
	state.window_width = window_width
	state.window_height = window_height
	state.buffer = make([dynamic][dynamic]rune, 0)
	append(&state.buffer, make([dynamic]rune, 0))
}

state_open_font :: proc(state: ^State, path: cstring, size: int) -> bool {
	state.font = TTF.OpenFont(path, c.int(size))
	if state.font == nil {
		return false
	}
	state.font_height = i32(TTF.FontHeight(state.font))
	return true
}

state_append_char :: proc(state: ^State, char: rune) {
	line := &state.buffer[state.cursor_y]

	if int(state.cursor_x) == len(line) {
		append(line, char)
	} else {
		inject_at(line, state.cursor_x, char)
	}
	state.cursor_x += 1
}

main :: proc() {
	state := State{}
	state_init(&state, DEFAULT_WINDOW_WIDTH, DEFAULT_WINDOW_HEIGHT)

	if SDL.Init(SDL.INIT_VIDEO) != 0 {
		fmt.eprintln("failed to init SDL")
	}

	window := SDL.CreateWindow(
		"Text editor",
		SDL.WINDOWPOS_CENTERED,
		SDL.WINDOWPOS_CENTERED,
		state.window_width,
		state.window_height,
		{.RESIZABLE},
	)
	if window == nil {
		fmt.eprintln("failed to create window")
		return
	}
	defer SDL.DestroyWindow(window)

	renderer := SDL.CreateRenderer(window, -1, {})
	if renderer == nil {
		fmt.eprintln("failed to create renderer")
		return
	}
	if TTF.Init() != 0 {
		fmt.eprintln("failed to init ttf")
		return
	}

	if !state_open_font(&state, "fonts/JetBrainsMono-Regular.ttf", 16) {
		err := SDL.GetErrorString()
		fmt.eprintln("failed to open font: ", err)
		return
	}

	render := true
	loop: for {
		// input

		start: time.Tick
		event: SDL.Event
		if SDL.WaitEvent(&event) {
			start = time.tick_now()

			#partial switch event.type {
			case .TEXTINPUT:
				state_append_char(&state, rune(event.text.text[0]))
				render = true
			case .KEYDOWN:
				#partial switch event.key.keysym.sym {
				case .v:
					if .LCTRL in event.key.keysym.mod {
						if SDL.HasClipboardText() {
							text := SDL.GetClipboardText()
							for c in string(text) {
								if c == '\n' {
									state.cursor_x = 0
									state.cursor_y += 1
									if int(state.cursor_y) == len(state.buffer) {
										append(&state.buffer, make([dynamic]rune, 0))
									}
								} else {
									state_append_char(&state, c)
								}
								render = true
							}
						}
					}
				case .TAB:
					state_append_char(&state, ' ')
					state_append_char(&state, ' ')
					render = true
				case .RETURN:
					line := &state.buffer[state.cursor_y]
					new_line := make([dynamic]rune, 0)
					if int(state.cursor_x) < len(line) {
						append(&new_line, ..line[state.cursor_x:])
						for i := len(line) - 1; i >= int(state.cursor_x); i -= 1 {
							pop(line)
						}
					}

					state.cursor_x = 0
					state.cursor_y += 1

					if int(state.cursor_y) == len(state.buffer) {
						append(&state.buffer, new_line)
					} else {
						inject_at(&state.buffer, state.cursor_y, new_line)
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
				case .UP:
					if state.cursor_y > 0 {
						state.cursor_y -= 1
						prev_line := &state.buffer[state.cursor_y]
						state.cursor_x = min(i32(len(prev_line)), state.cursor_x)
						render = true
					}
				case .DOWN:
					if int(state.cursor_y) < len(state.buffer) - 1 {
						state.cursor_y += 1
						next_line := &state.buffer[state.cursor_y]
						state.cursor_x = min(i32(len(next_line)), state.cursor_x)
						render = true
					}
				case .LEFT:
					if state.cursor_x == 0 && state.cursor_y > 0 {
						state.cursor_y -= 1
						prev_line := &state.buffer[state.cursor_y]
						state.cursor_x = i32(len(prev_line))
						render = true
					} else if state.cursor_x > 0 {
						state.cursor_x -= 1
						render = true
					}
				case .RIGHT:
					if len(state.buffer) > 0 {
						line := &state.buffer[state.cursor_y]

						if int(state.cursor_x) == len(line) &&
						   int(state.cursor_y) < len(state.buffer) - 1 {
							state.cursor_x = 0
							state.cursor_y += 1
							render = true
						} else if len(line) > 0 && int(state.cursor_x) < len(line) {
							state.cursor_x += 1
							render = true
						}
					}
				}
			case .WINDOWEVENT:
				if event.window.event == .SIZE_CHANGED {
					state.window_width = event.window.data1
					state.window_height = event.window.data2
					render = true
				}
			case .MOUSEWHEEL:
				scroll_speed := state.font_height

				switch {
				case event.wheel.y > 0:
					// up
					if state.viewport_y > 0 {
						state.viewport_y -= scroll_speed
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
						state.viewport_y += scroll_speed
						render = true
					}
				}
			case .QUIT:
				break loop
			}
		}

		// render

		if render {
			// clear
			SDL.SetRenderDrawColor(renderer, 0, 0, 0, 255)
			SDL.RenderClear(renderer)

			// render buffer

			for line, y in state.buffer {
				if len(line) == 0 {
					continue
				}

				rect := SDL.Rect {
					y = i32(y) * state.font_height - state.viewport_y,
					h = state.font_height,
				}
				if rect.y + rect.h < 0 ||
				   rect.x > state.window_width ||
				   rect.y > state.window_height {
					continue
				}

				line_str := utf8.runes_to_string(line[:])
				line_cstr := strings.clone_to_cstring(line_str)
				surface := TTF.RenderUTF8_Blended(
					state.font,
					line_cstr,
					SDL.Color{255, 255, 255, 255},
				)
				if surface == nil {
					err := SDL.GetErrorString()
					fmt.eprintln("failed to render text: ", err)
					return
				}
				defer SDL.FreeSurface(surface)
				rect.w = surface.w

				texture := SDL.CreateTextureFromSurface(renderer, surface)
				if texture == nil {
					err := SDL.GetErrorString()
					fmt.eprintln("failed to create texture from surface: ", err)
					return
				}
				defer SDL.DestroyTexture(texture)

				SDL.RenderCopy(renderer, texture, nil, &rect)
			}

			// render cursor

			{
				x, y, h: i32 = 0, state.font_height * state.cursor_y, state.font_height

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
				SDL.SetRenderDrawColor(renderer, 255, 255, 255, 255)
				if SDL.RenderFillRect(renderer, &dst) != 0 {
					err := SDL.GetErrorString()
					fmt.eprintln("failed to render cursor: ", err)
					return
				}

			}

			// render
			SDL.RenderPresent(renderer)
		}

		duration := time.tick_since(start)
		fmt.println("duration: ", duration)

		render = false
	}
}
