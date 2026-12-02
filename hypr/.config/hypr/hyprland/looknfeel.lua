-- hyprland/looknfeel.lua
-- Nord look'n'feel overrides for Hyprland.
-- Applied after Omarchy-style defaults; keeps our existing keybindings intact.

local nord = require("hyprland.colors")

-- General gaps & borders
hl.config({
    general = {
        gaps_in = 5,
        gaps_out = 10,
        border_size = 1,
        layout = "dwindle",
    },
})

-- Decoration: Nord rounded corners, Nord active/inactive borders
hl.config({
    decoration = {
        rounding = 8,
        rounding_power = 2.5,
        active_opacity = 1.00,
        inactive_opacity = 0.90,
        active_border_color = nord.accent,
        inactive_border_color = nord.muted,
        shadow = {
            enabled = true,
            range = 8,
            render_power = 3,
            color = nord.background .. "aa",
        },
        blur = {
            enabled = true,
            size = 6,
            passes = 1,
            vibrancy = 0.14,
        },
    },
})

-- dwindle layout tweaks
hl.config({
    dwindle = {
        preserve_split = true,
        pseudotile = true,
    },
})

-- master layout tweaks
hl.config({
    master = {
        new_status = "master",
    },
})

-- misc: disable the random Hyprland logo/anime background for a clean Nord look
hl.config({
    misc = {
        force_default_wallpaper = -1,
        disable_hyprland_logo = true,
    },
})
