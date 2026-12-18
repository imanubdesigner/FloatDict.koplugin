-- stub of device.lua: just enough screen for modules that scale sizes at load
return {
    screen = {
        getWidth = function() return 600 end,
        getHeight = function() return 800 end,
        scaleBySize = function(_, size) return size end,
    },
}
