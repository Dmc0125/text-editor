package main

import "core:c"
import "core:fmt"
import "core:strings"
import "core:time"
import "core:unicode/utf8"

import SDL "vendor:sdl2"
import TTF "vendor:sdl2/ttf"

DEFAULT_WINDOW_WIDTH :: 800
DEFAULT_WINDOW_HEIGHT :: 600

State :: struct {
	window_width:       int,
	window_height:      int,
	font:               ^TTF.Font,
	font_height:        i32,
	buffer:             [dynamic][dynamic]rune,
	cursor_x, cursor_y: i32,
}

state_init :: proc(state: ^State) {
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

main :: proc() {
	window := SDL.CreateWindow(
		"Text editor",
		SDL.WINDOWPOS_UNDEFINED,
		SDL.WINDOWPOS_UNDEFINED,
		DEFAULT_WINDOW_WIDTH,
		DEFAULT_WINDOW_HEIGHT,
		{.RESIZABLE},
	)
	if window == nil {
		fmt.eprintln("failed to create window")
		return
	}
	defer SDL.DestroyWindow(window)

	if TTF.Init() != 0 {
		fmt.eprintln("failed to init ttf")
		return
	}

	state := State{}
	state_init(&state)

	if !state_open_font(&state, "fonts/JetBrainsMono-Regular.ttf", 16) {
		err := SDL.GetErrorString()
		fmt.eprintln("failed to open font: ", err)
		return
	}

	renderer := SDL.CreateRenderer(window, -1, {})
	if renderer == nil {
		fmt.eprintln("failed to create renderer")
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
				line: ^[dynamic]rune

				if int(state.cursor_y) == len(state.buffer) {
					append(&state.buffer, make([dynamic]rune, 0))
					line = &state.buffer[state.cursor_y]
				} else {
					line = &state.buffer[state.cursor_y]
				}

				if int(state.cursor_x) == len(state.buffer[state.cursor_y]) {
					append(line, rune(event.text.text[0]))
				} else {
					rest := line[state.cursor_x:]
					line[state.cursor_x] = rune(event.text.text[0])
					copy(line[state.cursor_x + 1:], rest)
				}
				state.cursor_x += 1

				render = true
			case .KEYDOWN:
				#partial switch event.key.keysym.sym {
				case .RETURN:
					fmt.println(state)
					line := &state.buffer[state.cursor_y]
					new_line := make([dynamic]rune, 0)
					if int(state.cursor_x) < len(line) {
						append(&new_line, ..line[state.cursor_x:])
						for i := len(line) - 1; i >= int(state.cursor_x); i -= 1 {
							pop(line)
						}
					}

					fmt.println(new_line)

					state.cursor_x = 0
					state.cursor_y += 1

					if int(state.cursor_y) == len(state.buffer) {
						append(&state.buffer, new_line)
					} else {
						inject_at(&state.buffer, state.cursor_y, new_line)
					}

					render = true

					fmt.println(state)
				case .BACKSPACE:
					fmt.println(state)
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
					fmt.println(
						"window resized, new size: ",
						event.window.data1,
						"x",
						event.window.data2,
					)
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
				text := SDL.CreateTextureFromSurface(renderer, surface)
				if text == nil {
					err := SDL.GetErrorString()
					fmt.eprintln("failed to create texture from surface: ", err)
					return
				}
				defer SDL.DestroyTexture(text)
				SDL.RenderCopy(
					renderer,
					text,
					nil,
					&SDL.Rect{20, 20 + i32(y) * state.font_height, surface.w, surface.h},
				)
			}

			// render cursor

			{
				x, y, h: i32 = 20, 20 + state.font_height * state.cursor_y, state.font_height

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
				dst := SDL.Rect{x, y, 2, h}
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
		// fmt.println("duration: ", duration)

		render = false
	}
}
