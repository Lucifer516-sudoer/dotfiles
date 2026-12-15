-- hyprland/layer_rules.lua
-- Layer-shell (layer level 2) rules.
-- Keys verified against /usr/share/hypr/stubs/hl.meta.lua (HL.LayerRuleSpec).

-- Waybar runs a translucent surface (window#waybar in style.css uses
-- alpha(@background, 0.45)); without this rule the wallpaper shows through
-- unblurred and the bar reads as washed-out instead of frosted glass.
-- ignore_alpha keeps fully transparent regions (and the gaps between the
-- left/centre/right pills) unblurred so only the actual surfaces blur.
hl.layer_rule({
    name         = "waybar-blur",
    match        = { namespace = "^waybar$" },
    blur         = true,
    ignore_alpha = 0.2,
})

return true
