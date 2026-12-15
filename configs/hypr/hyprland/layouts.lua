-- ~/.config/hypr/hyprland/layouts.lua
--
local layouts = { "dwindle", "master", "scrolling", "monocle" }

local function set_layout(name)
    local ws = hl.get_active_workspace()
    if not ws then return end
    hl.workspace_rule({ workspace = ws.name, layout = name })
    hl.exec_cmd("notify-send -a 'Hyprland' 'Layout' '" .. name .. "'")
    -- TODO: I need to modify this notification, and in the future will start to use the quickshell for ricing
end

local function cycle_layout()
    local ws = hl.get_active_workspace()
    if not ws then return end
    local nxt = layouts[1]
    for i, l in ipairs(layouts) do
        if l == ws.tiled_layout then
            nxt = layouts[(i % #layouts) + 1]
            break
        end
    end
    set_layout(nxt)
end

hl.config({
    dwindle = {
        preserve_split = true,
    },
    master = {
        new_status = "master",
    },
    scrolling = {
        fullscreen_on_one_column = true,
    },
})


return {
    list = layouts,
    set = set_layout,
    cycle = cycle_layout,
}
