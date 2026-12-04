-- xwaylandvideobridge: keep its helper window invisible and out of the way.
--
-- The helper is a mapped 64x36 floating X11 window that shows up in the
-- middle of the screen (and in grim screenshots). Hyprland 0.57.2 ignores
-- `opacity = '0.0 override'` and `max_size` for it, but accepts removing the
-- default-opacity tag and a plain opacity (same pattern as steam.lua and
-- pip.lua). `move` is clamped to the top-left corner below the bar.
-- See docs/ideas/xwaylandvideobridge.md (quickshell docs) for follow-ups.
local bridge = { class = '^xwaylandvideobridge$' }

hl.window_rule { match = bridge, tag = '-default-opacity' }
hl.window_rule { match = bridge, float = true }
hl.window_rule { match = bridge, size = { 64, 36 } }
hl.window_rule { match = bridge, opacity = '0 0' }
hl.window_rule { match = bridge, move = { -200, -200 } }
hl.window_rule { match = bridge, no_anim = true }
hl.window_rule { match = bridge, no_initial_focus = true }
hl.window_rule { match = bridge, no_focus = true }
hl.window_rule { match = bridge, no_blur = true }
