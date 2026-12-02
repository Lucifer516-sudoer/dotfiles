-- hyprland/looknfeel.lua
-- Nord look'n'feel overrides for Hyprland.
-- Keys verified against locally installed `hyprctl descriptions`.
-- Omarchy is visual/structural inspiration only; keys are our own.

local nord = require("hyprland.colors")

-- General gaps & borders
hl.config({
    general = {
        gaps_in = 5,
        gaps_out = 10,
        border_size = 1,
        layout = "dwindle",
        col = {
            active_border   = nord.accent,
            inactive_border = nord.muted,
        },
    },
})

-- Decoration: Nord rounded corners, Nord active/inactive borders
hl.config({
    decoration = {
        rounding = 8,
        rounding_power = 2.5,
        active_opacity = 1.00,
        inactive_opacity = 0.90,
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
