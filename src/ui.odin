package main

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:strings"
import "core:unicode/utf8"

import SDL "vendor:sdl2"
import TTF "vendor:sdl2/ttf"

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

FileExplorerPanel :: struct {
	rect: SDL.Rect,
}

EditorPanel :: struct {
	rect:                SDL.Rect,
	line_number_bar_w:   i32,
	buffer_x:            i32,
	cursor_rect:         SDL.Rect,
	show_cursor:         bool,

	// scroll
	scroll_x, scroll_y:  i32,
	scroll_offset:       i32,
	last_visible_line_y: i32,
	lines_per_screen:    i32,
	scroll_speed:        i32,

	// colors
	bg_color:            SDL.Color,
	cursor_color:        SDL.Color,
}

editor_panel_init :: proc(panel: ^EditorPanel, state: ^State) {
	panel.bg_color = SDL.Color{10, 10, 10, 255}
	panel.cursor_color = SDL.Color{255, 255, 255, 255}

	panel.line_number_bar_w = state.font_code.char_width * 6
	panel.buffer_x = panel.rect.x + panel.line_number_bar_w
	panel.scroll_offset = state.font_code.char_width * 2
	panel.scroll_speed = state.font_code.char_height

	panel.cursor_rect = SDL.Rect {
		w = 2,
		h = state.font_code.char_height,
	}

	editor_panel_layout(panel, state)
}

editor_panel_layout :: proc(panel: ^EditorPanel, state: ^State) {
	panel.rect.h = state.window_height - state.bottom_bar.rect.h
	panel.rect.w = state.window_width
	panel.rect.x = 0
	panel.rect.y = 0

	panel.last_visible_line_y =
		(panel.rect.h / state.font_code.char_height - 1) * state.font_code.char_height
	panel.lines_per_screen = panel.rect.h / state.font_code.char_height
}

editor_panel_scroll_up :: proc(panel: ^EditorPanel, state: ^State) {
	line_y := state.cursor_line * state.font_code.char_height
	if line_y - panel.scroll_y == 0 {
		panel.scroll_y -= state.font_code.char_height
	}
}

editor_panel_scroll_down :: proc(panel: ^EditorPanel, state: ^State) {
	line_y := (state.cursor_line) * state.font_code.char_height - panel.scroll_y
	if line_y == panel.last_visible_line_y {
		panel.scroll_y += state.font_code.char_height
	}
}

editor_panel_scroll_right :: proc(panel: ^EditorPanel, state: ^State) -> bool {
	cursor_line := state.buffer[state.cursor_line]
	cursor_abs_x := panel.buffer_x - panel.scroll_x
	advance: i32

	for i in 0 ..< state.cursor_char {
		c := cursor_line[i]
		if TTF.GlyphMetrics32(state.font_code.font, c, nil, nil, nil, nil, &advance) != 0 {
			return false
		}
		cursor_abs_x += advance
	}

	if cursor_abs_x > panel.rect.x + panel.rect.w - panel.scroll_offset {
		panel.scroll_x += advance
	}

	return true
}

editor_panel_scroll_left :: proc(panel: ^EditorPanel, state: ^State) -> bool {
	cursor_line := state.buffer[state.cursor_line]
	cursor_abs_x := panel.buffer_x - panel.scroll_x
	advance: i32

	for i in 0 ..= state.cursor_char {
		if int(i) == len(cursor_line) {
			break
		}
		c := cursor_line[i]
		if TTF.GlyphMetrics32(state.font_code.font, c, nil, nil, nil, nil, &advance) != 0 {
			return false
		}
		cursor_abs_x += advance
	}

	if cursor_abs_x < panel.buffer_x {
		panel.scroll_x -= advance
	}

	return true
}

editor_panel_render :: proc(panel: ^EditorPanel, state: ^State) -> bool {
	context.allocator = context.temp_allocator

	SDL.SetRenderDrawColor(state.renderer, expand_values(panel.bg_color))
	SDL.RenderFillRect(state.renderer, &panel.rect)

	render_cursor :: proc(
		state: ^State,
		panel: ^EditorPanel,
		line: []rune,
		line_idx: int,
		y: i32,
	) -> bool {
		if panel.show_cursor && i32(line_idx) == state.cursor_line {
			panel.cursor_rect.y = y
			panel.cursor_rect.x = panel.buffer_x - panel.scroll_x

			for i in 0 ..< state.cursor_char {
				advance: i32
				if TTF.GlyphMetrics32(
					   state.font_code.font,
					   line[i],
					   nil,
					   nil,
					   nil,
					   nil,
					   &advance,
				   ) !=
				   0 {
					return false
				}
				panel.cursor_rect.x += advance
			}

			SDL.SetRenderDrawColor(state.renderer, expand_values(panel.cursor_color))
			if SDL.RenderFillRect(state.renderer, &panel.cursor_rect) != 0 {
				return false
			}
		}

		return true
	}

	for line, line_idx in state.buffer {
		y := panel.rect.y + i32(line_idx) * state.font_code.char_height - panel.scroll_y
		if y < panel.rect.y || y > panel.rect.y + panel.rect.h {
			continue
		}

		// render line number
		{
			line_number := fmt.tprintf("%d", line_idx + 1)
			line_number_rect := SDL.Rect {
				x = panel.rect.x + panel.line_number_bar_w - state.font_code.char_width * i32(len(line_number)) - state.font_code.char_width,
				y = y,
			}
			if !render_text(
				state.renderer,
				&state.font_code,
				line_number_rect,
				line_number,
				SDL.Color{150, 150, 150, 255},
			) {
				return false
			}

			if len(line) == 0 {
				if !render_cursor(state, panel, []rune{}, line_idx, y) {
					return false
				}
				continue
			}
		}

		// render line

		char_x := panel.buffer_x - panel.scroll_x

		for c, char_idx in line {
			surface := TTF.RenderGlyph32_Blended(state.font_code.font, c, panel.cursor_color)
			if surface == nil {
				return false
			}
			defer SDL.FreeSurface(surface)

			rect := SDL.Rect {
				x = char_x,
				y = y,
				w = surface.w,
				h = surface.h,
			}

			if rect.x + rect.w < panel.buffer_x {
				char_x += surface.w
				continue
			}
			if rect.x > panel.rect.x + panel.rect.w {
				break
			}

			texture := SDL.CreateTextureFromSurface(state.renderer, surface)
			if texture == nil {
				return false
			}
			defer SDL.DestroyTexture(texture)

			SDL.SetRenderDrawColor(state.renderer, expand_values(panel.bg_color))
			if SDL.RenderCopy(state.renderer, texture, nil, &rect) != 0 {
				return false
			}

			char_x += surface.w
		}

		if !render_cursor(state, panel, line[:], line_idx, y) {
			return false
		}
	}

	return true
}

BottomBar :: struct {
	rect:      SDL.Rect,
	bg_color:  SDL.Color,
	mode_rect: SDL.Rect,
}

bottom_bar_init :: proc(bar: ^BottomBar, state: ^State) {
	bar.bg_color = SDL.Color{20, 20, 20, 255}
	bottom_bar_layout(bar, state)
}

bottom_bar_layout :: proc(bar: ^BottomBar, state: ^State) {
	bar.rect.h = i32(f32(state.font_small.char_height) * 1.5)
	bar.rect.w = state.window_width
	bar.rect.x = 0
	bar.rect.y = state.window_height - bar.rect.h

	bar.mode_rect = SDL.Rect {
		x = bar.rect.x + 5,
		y = bar.rect.y + bar.rect.h / 2 - state.font_small.char_height / 2,
		h = state.font_small.char_height,
	}
}

bottom_bar_render :: proc(bar: ^BottomBar, state: ^State) -> bool {
	context.allocator = context.temp_allocator

	SDL.SetRenderDrawColor(state.renderer, expand_values(bar.bg_color))
	SDL.RenderFillRect(state.renderer, &bar.rect)

	// render mode

	return render_text(
		state.renderer,
		&state.font_small,
		bar.mode_rect,
		fmt.tprintf("Mode: %s", state.mode),
		SDL.Color{180, 180, 180, 255},
	)
}
