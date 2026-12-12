local wezterm = require 'wezterm'
local config = wezterm.config_builder()

-- Appearance
config.color_scheme = 'OneDark (base16)'
config.font_size = 13.0
config.hide_tab_bar_if_only_one_tab = true
config.window_decorations = 'RESIZE'
config.window_background_opacity = 0.95
config.macos_window_background_blur = 20

-- Behavior
config.scrollback_lines = 10000
config.audible_bell = 'Disabled'

-- macOS Option key split: Left Option as Meta/Alt, Right Option for composed chars (@, #, ~, [, {)
config.send_composed_key_when_left_alt_is_pressed = false
config.send_composed_key_when_right_alt_is_pressed = true

return config
