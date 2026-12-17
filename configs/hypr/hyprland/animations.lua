---
--- curves
---
--- beziers
hl.curve(
    "string_of_an_archer",
    {
        type = "bezier",
        points = {
            { 0.27, 0 }, { 0.58, 1.15 },
        },
    }
)

hl.curve(
    "forget_the_string",
    {
        type = "bezier",
        points = {
            { 0.08, 0.39 }, { 0.98, 0.69 },
        },
    }
)

hl.curve(
    "the_string_is_moving",
    {
        type = "bezier",
        points = {
            { 0.73, 0.74 }, { 1, 0.63 },
        },
    }
)

--- springs
hl.curve("rubber",
    {
        type = "spring",
        mass = 1,
        stiffness = 70,
        damping = 10,
    }
)


----------
----------
----------


---
--- animations
---

--------------
--- Windows---
--------------

hl.animation(
    {
        leaf = "windowsIn",
        enabled = true,
        style = "slide",
        speed = 4,
        -- bezier = "string_of_an_archer"
        spring = "rubber"
    }
)


hl.animation(
    {
        leaf = "windowsOut",
        enabled = true,
        style = "gnomed",
        speed = 3,
        bezier = "forget_the_string"
    }
)

hl.animation(
    {
        leaf = "windowsMove",
        enabled = true,
        style = "slide",
        speed = 5,
        bezier = "the_string_is_moving"
    }
)


--------------
--- Fading ---
--------------

hl.animation(
    {
        leaf = "fadeSwitch",
        enabled = true,
        speed = 4,
        bezier = "the_string_is_moving"
    }
)



------------------
--- Workspace ----
------------------

hl.animation(
    {
        leaf = "workspaces",
        enabled = true,
        speed = 5,
        spring = 'rubber',
    }
)
