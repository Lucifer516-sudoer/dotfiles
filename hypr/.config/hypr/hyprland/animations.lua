-- Hyprland 0.55+ Lua Configuration
-- Animation curves and rules. Visual/structural inspiration from Omarchy;
-- keys verified against locally installed `hyprctl descriptions`.
-- All decoration/general/misc config lives in looknfeel.lua to avoid
-- conflicting hl.config() calls.

-- Bezier curves for smooth, distinct motion
hl.curve("default", { type = "bezier", points = { { 0.22, 1.00 }, { 0.36, 1.00 } } })
hl.curve("smoothInOut", { type = "bezier", points = { { 0.40, 0.00 }, { 0.20, 1.00 } } })
hl.curve("quick", { type = "bezier", points = { { 0.16, 0.84 }, { 0.44, 1.00 } } })
hl.curve("pop", { type = "bezier", points = { { 0.20, 1.00 }, { 0.30, 1.00 } } })
hl.curve("spring", { type = "spring", damping = 18, stiffness = 200 })
-- "linear" is a builtin curve name in Hyprland; no need to redefine it.

-- Animation rules — enabled and snappy for a lively, riced feel
hl.animation({ leaf = "global",        enabled = true, speed = 10.0, bezier = "default" })
hl.animation({ leaf = "border",        enabled = true, speed = 6.0,  bezier = "smoothInOut" })
hl.animation({ leaf = "windows",       enabled = true, speed = 7.0,  bezier = "smoothInOut" })
hl.animation({ leaf = "windowsIn",     enabled = true, speed = 6.0,  bezier = "pop",       style = "popin 90%" })
hl.animation({ leaf = "windowsOut",    enabled = true, speed = 4.0,  bezier = "spring",    style = "popout 90%" })
hl.animation({ leaf = "fadeIn",        enabled = true, speed = 2.0,  bezier = "quick" })
hl.animation({ leaf = "fadeOut",       enabled = true, speed = 2.0,  bezier = "quick" })
hl.animation({ leaf = "fade",          enabled = true, speed = 4.0,  bezier = "smoothInOut" })
hl.animation({ leaf = "layers",        enabled = true, speed = 5.0,  bezier = "smoothInOut" })
hl.animation({ leaf = "layersIn",      enabled = true, speed = 5.0,  bezier = "smoothInOut", style = "fade" })
hl.animation({ leaf = "layersOut",     enabled = true, speed = 3.0,  bezier = "linear",    style = "fade" })
hl.animation({ leaf = "fadeLayersIn",  enabled = true, speed = 3.0,  bezier = "quick" })
hl.animation({ leaf = "fadeLayersOut", enabled = true, speed = 2.5,  bezier = "quick" })
hl.animation({ leaf = "workspaces",    enabled = true, speed = 2.5,  bezier = "smoothInOut", style = "fade" })
hl.animation({ leaf = "workspacesIn",  enabled = true, speed = 2.0,  bezier = "quick",     style = "fade" })
hl.animation({ leaf = "workspacesOut", enabled = true, speed = 3.0,  bezier = "smoothInOut", style = "fade" })
hl.animation({ leaf = "zoomFactor",    enabled = true, speed = 8.0,  bezier = "quick" })
